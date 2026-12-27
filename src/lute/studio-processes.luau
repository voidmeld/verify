--!strict

local fs = require "@std/fs"
local json = require "@std/json"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"
local Powershell = require "./powershell"
local Common = require "./studio-common"

export type Proc = { pid: number, ppid: number, command: string }
export type Deps = {
	list: () -> { Proc },
	signal: (pid: number, name: "TERM" | "KILL") -> (),
	wait: (seconds: number) -> (),
	now: () -> number,
}
export type Cleanup = { terminated: { number }, survivors: { number } }
export type Options = { root: number?, markers: { string }?, termSeconds: number?, killSeconds: number? }
export type Listing = () -> ({ Proc }, string?)
export type Studio = {
	pid: number,
	ppid: number,
	command: string,
	executable: string,
	arguments: { string },
	flags: { [string]: string },
	place: string?,
}
export type Inventory = { status: "ok", studios: { Studio } } | { status: "error", reason: string }

local STUDIO = "RobloxStudio"
local EXECUTABLE = if system.win32 then "RobloxStudioBeta.exe" else "/Contents/MacOS/RobloxStudio"
local LISTING =
	"Get-CimInstance Win32_Process | ForEach-Object { '{0} {1} {2}' -f $_.ProcessId, $_.ParentProcessId, ($_.CommandLine -replace '[\\r\\n]', ' ') }"

local function parse(text: string): { Proc }
	local procs: { Proc } = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		local pid, ppid, cmd = string.match(line, "^%s*(%d+)%s+(%d+)%s*(.*)$")
		if pid ~= nil then
			table.insert(procs, { pid = assert(tonumber(pid)), ppid = assert(tonumber(ppid)), command = assert(cmd) })
		end
	end
	return procs
end

local function listing(): ({ Proc }, string?)
	local res = if system.win32
		then process.run(Powershell.command(LISTING))
		else process.run { "ps", "-A", "-ww", "-o", "pid=,ppid=,command=" }
	return if res.ok then parse(res.stdout) else {}, if res.ok then nil else "Studio process inventory failed"
end

local function defaults(): Deps
	return {
		list = function(): { Proc }
			return (listing())
		end,
		signal = function(pid: number, name: "TERM" | "KILL")
			local id = tostring(pid)
			if system.win32 then
				process.run(if name == "KILL" then { "taskkill", "/F", "/PID", id } else { "taskkill", "/PID", id })
			else
				process.run { "kill", "-" .. name, id }
			end
		end,
		wait = Common.wait,
		now = os.clock,
	}
end

local function spawn(argv: { string }, marker: string, deadline: number, list: (() -> { Proc })?): number
	local listProcs = list or defaults().list
	local quiet: process.ProcessRunOptions = { stdio = "none" }
	local launch: { failure: string?, exited: boolean } = { failure = nil, exited = false }
	task.spawn(function()
		local ran, res = pcall(process.run, argv, quiet)
		if not ran then
			launch.failure = tostring(res)
		end
		launch.exited = true
	end)
	local parent = process.pid()
	while not launch.exited and os.clock() < deadline do
		for _, proc in listProcs() do
			if proc.ppid == parent and string.find(proc.command, marker, 1, true) ~= nil then
				return proc.pid
			end
		end
		task.wait(0.25)
	end
	error(
		"the launched process was not observed: "
			.. (launch.failure or if launch.exited then "it exited first" else "the deadline passed"),
		0
	)
end

local function windowsStart(executable: string, place: string): string
	local function lit(v: string): string
		return "'" .. string.gsub(v, "'", "''") .. "'"
	end
	local args = '-task EditFile -localPlaceFile "' .. string.gsub(place, "/", "\\") .. '"'
	return "$ErrorActionPreference = 'Stop'\n$studio = Start-Process -FilePath "
		.. lit(executable)
		.. " -ArgumentList "
		.. lit(args)
		.. " -WindowStyle Maximized -PassThru\n$studio.Id"
end

local function start(executable: string, place: string, _marker: string, _deadline: number, log: string): number
	local launched: process.ProcessResult
	if system.win32 then
		local cmd = Powershell.command(windowsStart(executable, place))
		table.insert(cmd, 2, "Hidden")
		table.insert(cmd, 2, "-WindowStyle")
		launched = process.run(cmd)
	else
		launched = process.run {
			"sh",
			"-c",
			'"$1" -task EditFile -localPlaceFile "$2" >"$3" 2>&1 & echo $!',
			"verify-studio",
			executable,
			place,
			log,
		}
	end
	assert(launched.ok, launched.stderr)
	local matched = string.match(launched.stdout, if system.win32 then "^%s*(%d+)%s*$" else "%d+")
	return assert(if matched ~= nil then tonumber(matched) else nil, "Studio launch did not return a process id")
end

local function snapshot(deps: Deps?): { [number]: boolean }
	local before: { [number]: boolean } = {}
	for _, proc in (deps or defaults()).list() do
		if string.find(proc.command, STUDIO, 1, true) ~= nil then
			before[proc.pid] = true
		end
	end
	return before
end

local function owned(procs: { Proc }, before: { [number]: boolean }, root: number?, markers: { string }?): { number }
	local byPid: { [number]: Proc }, studios: { Proc } = {}, {}
	local roots: { [number]: boolean } = if root ~= nil then { [root] = true } else {}
	local extra: { string } = markers or {}
	for _, proc in procs do
		byPid[proc.pid] = proc
		if not before[proc.pid] and string.find(proc.command, STUDIO, 1, true) ~= nil then
			table.insert(studios, proc)
			for _, m in extra do
				if string.find(proc.command, m, 1, true) ~= nil then
					roots[proc.pid] = true
					break
				end
			end
		end
	end
	local pids: { number } = {}
	for _, proc in studios do
		local walk: Proc? = proc
		for _ = 1, 64 do
			if walk == nil then
				break
			elseif roots[walk.pid] then
				table.insert(pids, proc.pid)
				break
			end
			walk = byPid[walk.ppid]
		end
	end
	return pids
end

local function alive(deps: Deps, pids: { number }): { number }
	local present: { [number]: boolean }, rem: { number } = {}, {}
	for _, proc in deps.list() do
		present[proc.pid] = true
	end
	for _, pid in pids do
		if present[pid] then
			table.insert(rem, pid)
		end
	end
	return rem
end

local function reap(before: { [number]: boolean }, options: Options?, injected: Deps?): Cleanup
	local deps, settings: Options = injected or defaults(), options or {}
	local targets = owned(deps.list(), before, settings.root, settings.markers)
	if #targets == 0 then
		return { terminated = {}, survivors = {} }
	end
	local function signalWait(pids: { number }, sig: "TERM" | "KILL", seconds: number): { number }
		for _, pid in pids do
			deps.signal(pid, sig)
		end
		local deadline, rem = deps.now() + seconds, alive(deps, pids)
		while #rem > 0 and deps.now() < deadline do
			deps.wait(0.25)
			rem = alive(deps, pids)
		end
		return rem
	end
	local rem = signalWait(signalWait(targets, "TERM", settings.termSeconds or 3), "KILL", settings.killSeconds or 3)
	local stuck: { [number]: boolean }, gone: { number } = {}, {}
	for _, pid in rem do
		stuck[pid] = true
	end
	for _, pid in targets do
		if not stuck[pid] then
			table.insert(gone, pid)
		end
	end
	return { terminated = gone, survivors = rem }
end

local function tokens(command: string): { string }
	local values: { string }, pos = {}, 1
	while true do
		local start = string.find(command, "%S", pos)
		if start == nil then
			break
		end
		local value: string
		if string.sub(command, start, start) == '"' then
			local close = string.find(command, '"', start + 1, true) or #command + 1
			value, pos = string.sub(command, start + 1, close - 1), close + 1
		else
			local finish = string.find(command, "%s", start) or #command + 1
			value, pos = string.sub(command, start, finish - 1), finish
		end
		table.insert(values, (string.gsub(value, "\\", "/")))
	end
	return values
end

local function describe(proc: Proc): Studio?
	local argv = tokens(proc.command)
	local exe = argv[1]
	if exe == nil or string.sub(exe, -#EXECUTABLE) ~= EXECUTABLE then
		return nil
	end
	table.remove(argv, 1)
	local flags: { [string]: string }, place: string? = {}, nil
	for i, v in argv do
		local name = string.match(v, "^%-%-?(.+)$")
		if name ~= nil and flags[name] == nil and argv[i + 1] ~= nil then
			flags[name] = argv[i + 1]
		end
		local enc = string.match(v, "localPlaceFile:(.+)$")
		if enc ~= nil and place == nil then
			place = (
				string.gsub(enc, "%%(%x%x)", function(hex: string): string
					return string.char(assert(tonumber(hex, 16)))
				end)
			)
		end
	end
	local protocol = flags.protocolString
	if protocol and string.match(protocol, "^roblox%-studio:1%+") then
		for name, value in string.gmatch(protocol, "%+(%w+):([^+]+)") do
			if name == "task" or name == "placeId" or name == "universeId" then
				flags[name] = flags[name] or value
			end
		end
	end
	return {
		pid = proc.pid,
		ppid = proc.ppid,
		command = proc.command,
		executable = exe,
		arguments = argv,
		flags = flags,
		place = place,
	}
end

local function inventory(list: Listing?): Inventory
	local procs, reason = (list or listing)()
	if reason ~= nil then
		return { status = "error", reason = reason }
	end
	local studios: { Studio } = {}
	for _, proc in procs do
		local s = describe(proc)
		if s ~= nil then
			table.insert(studios, s)
		end
	end
	table.sort(studios, function(a: Studio, b: Studio): boolean
		return a.pid < b.pid
	end)
	return { status = "ok", studios = studios }
end

local function read(path: string): Cleanup?
	if not fs.exists(path) then
		return nil
	end
	local ok, val: unknown = pcall(json.deserialize, fs.readFileToString(path))
	if not ok or type(val) ~= "table" then
		return nil
	end
	local survivors: { number } = {}
	if type(val.survivors) == "table" then
		for _, pid in val.survivors do
			if type(pid) == "number" then
				table.insert(survivors, pid)
			end
		end
	end
	return { terminated = {}, survivors = survivors }
end

return {
	inventory = inventory,
	read = read,
	snapshot = snapshot,
	reap = reap,
	owned = owned,
	defaults = defaults,
	parse = parse,
	spawn = spawn,
	start = start,
	windowsStart = windowsStart,
}
