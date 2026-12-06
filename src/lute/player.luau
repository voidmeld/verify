--!strict

local fs = require "@std/fs"
local system = require "@std/system"
local task = require "@std/task"
local json = require "@std/json"
local Core = require "../core"
local Channel = require "../roblox/report-channel"
local Bounded = require "./bounded"
local Wire = require "./wire"

export type Session = {
	read: (remainingSeconds: number) -> string,
	alive: (remainingSeconds: number) -> boolean,
	close: () -> (),
}
export type Backend = {
	now: () -> number,
	sleep: (number) -> (),
	launch: (url: string, deadline: number) -> Session,
}
export type Selection = { caseIds: { string }?, entry: string? }
export type ReadReport = (runId: string, deadline: number) -> unknown
export type Options = {
	logPath: string?,
	readReport: ReadReport?,
	reportIntervalSeconds: number?,
	caseIds: { string }?,
	entry: string?,
	placeId: number,
	runId: string,
	deadlineSeconds: number?,
	backend: Backend?,
}

local function encode(value: string): string
	return (string.gsub(value, "[^%w%-%._~]", function(byte)
		return string.format("%%%02X", string.byte(byte))
	end))
end

local function url(placeId: number, runId: string, selection: Selection?): string
	assert(placeId > 0 and placeId <= 9007199254740991 and placeId % 1 == 0, "Player requires a published place id")
	assert(runId ~= "" and #runId <= 256, "Player requires a unique run id of at most 256 bytes")
	local fields: json.Object = { verifyRun = runId }
	if selection ~= nil then
		if selection.entry ~= nil then
			assert(selection.entry ~= "", "Player entry must not be empty")
			fields.verifyEntry = selection.entry
		end
		if selection.caseIds ~= nil then
			local seen: { [string]: boolean } = {}
			local ids: json.Array = {}
			for _, id in selection.caseIds do
				assert(id ~= "" and not seen[id], "Player case ids must be unique and nonempty")
				seen[id] = true
				table.insert(ids, id)
			end
			assert(#ids > 0, "Player case selection must not be empty")
			fields.verifyCases = ids
		end
	end
	return "roblox://placeId=" .. string.format("%.0f", placeId) .. "&launchData=" .. encode(json.serialize(fields))
end

local function command(argv: { string }, seconds: number): Bounded.Result
	assert(seconds > 0, "Player launch deadline expired")
	local result = Bounded.run(argv, math.min(seconds, 3))
	assert(not result.timedOut, "Player host command timed out")
	return result
end

local function players(listing: string): ({ number }, { [number]: boolean })
	local values: { number } = {}
	local trays: { [number]: boolean } = {}
	for line in string.gmatch(listing, "[^\n]+") do
		local digits, executable, rest = string.match(line, "^%s*(%d+)%s+(%S+)(.*)$")
		if digits ~= nil and executable ~= nil and string.match(executable, "/RobloxPlayer$") ~= nil then
			local value = assert(tonumber(digits))
			if string.find(rest or "", " -launchToTray", 1, true) ~= nil then
				trays[value] = true
			else
				table.insert(values, value)
			end
		end
	end
	return values, trays
end

local function pids(seconds: number): ({ number }, { [number]: boolean })
	local result = command({ "/bin/ps", "-axo", "pid=,args=" }, seconds)
	assert(result.ok, result.stderr)
	return players(result.stdout)
end

local TRAY_ADOPT_SECONDS = 5

local function modified(path: string, seconds: number): number
	local result = command({ "/usr/bin/stat", "-f", "%m", path }, seconds)
	return if result.ok then tonumber((string.gsub(result.stdout, "%s", ""))) or 0 else 0
end

local function identity(pid: number, seconds: number): string
	local result = command({ "/bin/ps", "-p", tostring(pid), "-o", "lstart=,comm=" }, seconds)
	return if result.ok then result.stdout else ""
end

local WINDOWS_UNSUPPORTED =
	"the reference Player launcher supports macOS only: on Windows one launch starts more than one Player process and no open-file query binds the report log to one of them; supply a backend"

local function supported(): (boolean, string?)
	if system.win32 then
		return false, WINDOWS_UNSUPPORTED
	end
	return true, nil
end

local function nativeLaunch(address: string, deadline: number): Session
	local able, reason = supported()
	assert(able, reason)
	assert(fs.exists "/Applications/Roblox.app", "reference Player launcher requires Roblox.app on macOS")
	local before, trays = pids(deadline - os.clock())
	assert(#before == 0, "close existing Roblox Player before launching an isolated test")
	local launchedAt = os.time()
	local opened = command({ "/usr/bin/open", address }, deadline - os.clock())
	assert(opened.ok, opened.stderr)
	local openedAt = os.clock()
	local pid: number? = nil
	while pid == nil do
		local found, idle = pids(deadline - os.clock())
		assert(#found <= 1, "multiple Players appeared; refusing ambiguous process ownership")
		pid = found[1]
		if pid == nil and os.clock() - openedAt >= TRAY_ADOPT_SECONDS then
			local only: number? = nil
			local count = 0
			for tray in idle do
				if trays[tray] then
					only = tray
					count += 1
				end
			end
			assert(count <= 1, "multiple idle Players took the launch; refusing ambiguous process ownership")
			pid = only
		end
		if pid == nil then
			task.wait(math.min(0.1, math.max(0, deadline - os.clock())))
		end
	end
	local owned = pid
	assert(owned ~= nil)
	local started = identity(owned, 2)
	assert(
		started ~= "" and string.find(started, "/RobloxPlayer", 1, true) ~= nil,
		"new Player process identity was not confirmed"
	)
	local closed = false
	local function same(seconds: number): boolean
		return not closed and identity(owned, seconds) == started
	end
	local function close()
		if same(2) then
			local result = command({ "kill", "-KILL", tostring(owned) }, 2)
			assert(result.ok, "could not stop owned Player: " .. result.stderr)
		end
		closed = true
	end
	return {
		alive = same,
		close = close,
		read = function(seconds)
			local files = command({ "/usr/sbin/lsof", "-a", "-p", tostring(owned), "-Fn" }, seconds)
			assert(files.ok, "cannot identify the owned Player log: " .. files.stderr)
			local candidates: { string } = {}
			for line in string.gmatch(files.stdout, "[^\n]+") do
				local file = string.match(line, "^n(.+)$")
				if
					file ~= nil
					and string.find(file, "/Logs/Roblox/", 1, true)
					and string.find(file, "_Player_", 1, true)
					and string.sub(file, -4) == ".log"
					and not table.find(candidates, file)
					and modified(file, seconds) >= launchedAt - 1
				then
					table.insert(candidates, file)
				end
			end
			table.sort(candidates)
			local bytes: { string } = {}
			for _, file in candidates do
				table.insert(bytes, fs.readFileToString(file))
			end
			return table.concat(bytes, "\n")
		end,
	}
end

local NATIVE: Backend = {
	now = os.clock,
	sleep = function(seconds: number)
		task.wait(seconds)
	end,
	launch = nativeLaunch,
}

local function fromLog(bytes: string, runId: string): Core.Report?
	local complete = string.match(bytes, "^(.*)\n") or ""
	local payload, reason = Core.receipt(complete, "VERIFY_REPORT")
	if payload ~= nil then
		return Channel.receive(Wire.parse(payload), runId)
	end
	assert(reason == "no tagged record was emitted" or string.find(reason or "", " is missing", 1, true) ~= nil, reason)
	return nil
end

local function fromStore(readReport: ReadReport, runId: string, deadline: number): Core.Report?
	local value = readReport(runId, deadline)
	if value == nil then
		return nil
	end
	local envelope = if type(value) == "string" then Wire.parse(value) else value
	return Channel.receive(envelope, runId)
end

local function run(options: Options): Core.BatchOutcome
	local address = url(options.placeId, options.runId, { caseIds = options.caseIds, entry = options.entry })
	local seconds = options.deadlineSeconds or 90
	assert(seconds > 0 and seconds < math.huge, "Player deadline must be finite and positive")
	local interval = options.reportIntervalSeconds or 0.1
	assert(interval > 0 and interval < math.huge, "Player report interval must be finite and positive")
	local readReport = options.readReport
	assert(
		readReport == nil or options.logPath == nil,
		"logPath saves Player log bytes and does not apply to a readReport channel"
	)
	local backend = options.backend or NATIVE
	local deadline = backend.now() + seconds
	local session: Session? = nil
	local timedOut = false
	local lastBytes = ""
	local ok, result = pcall(function(): Core.Report
		local active = backend.launch(address, deadline)
		session = active
		while true do
			local remaining = deadline - backend.now()
			if remaining <= 0 then
				timedOut = true
				error("Player did not emit a complete report before its deadline", 0)
			end
			local report: Core.Report? = nil
			local reader = readReport
			if reader ~= nil then
				report = fromStore(reader, options.runId, deadline)
			else
				lastBytes = active.read(remaining)
				report = fromLog(lastBytes, options.runId)
			end
			if backend.now() >= deadline then
				timedOut = true
				error("Player report arrived after its deadline", 0)
			end
			if report ~= nil then
				return report
			end
			assert(active.alive(math.max(0.001, deadline - backend.now())), "Player exited without a complete report")
			backend.sleep(math.min(interval, math.max(0, deadline - backend.now())))
		end
	end)
	local saved, saveError = pcall(function()
		if options.logPath ~= nil then
			fs.writeStringToFile(options.logPath, lastBytes)
		end
	end)
	local cleanupOk, cleanupError = pcall(function()
		if session ~= nil then
			(session).close()
		end
	end)
	if not cleanupOk then
		return {
			status = "faulted",
			detail = "Player cleanup failed: " .. tostring(cleanupError) .. (if ok
				then ""
				else "; " .. tostring(result)),
		}
	end
	if not saved then
		return { status = "faulted", detail = "Player log could not be saved: " .. tostring(saveError) }
	end
	if not ok then
		return {
			status = if timedOut or backend.now() >= deadline then "timed_out" else "faulted",
			detail = tostring(result),
		}
	end
	return { status = "returned", report = result }
end

return { run = run, url = url, supported = supported, players = players }
