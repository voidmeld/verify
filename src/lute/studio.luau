--!strict

local fs = require "@std/fs"
local json = require "@std/json"
local process = require "@std/process"
local Core = require "../core"
local Bounded = require "./bounded"
local ExitStatus = require "./exit-status"
local Files = require "./files"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Common = require "./studio-common"
local Detached = require "./studio-detached"
local Device = require "./studio-device"
local Identity = require "./studio-identity"
local Install = require "./studio-install"
local Launch = require "./studio-launch"
local Logs = require "./studio-logs"
local Processes = require "./studio-processes"
local Reply = require "./studio-reply"
local Wire = require "./wire"

export type Identity = Identity.Identity
export type Options = {
	finalCapture: boolean?,
	players: number?,
	place: string?,
	code: string,
	runner: boolean?,
	worker: string?,
	attach: Attach.Options?,
	context: ("Server" | "Client")?,
	studioExecutable: string?,
	mcpExecutable: string?,
	deadlineSeconds: number?,
	directory: string?,
	progressFile: string?,
	identity: Identity?,
	device: string?,
}
export type HostOptions = {
	finalCapture: boolean?,
	players: number?,
	place: string?,
	worker: string?,
	attach: Attach.Options?,
	context: ("Server" | "Client")?,
	studioExecutable: string?,
	mcpExecutable: string?,
	deadlineSeconds: number?,
	directory: string?,
	capabilities: { string },
	codeForBatch: (Core.PlanBatch) -> string,
}

local fault = Common.fault

local function worker(path: string)
	local fields = Wire.record(Wire.parse(fs.readFileToString(path)))
	local function textField(name: string): string
		local value = fields[name]
		assert(type(value) == "string" and value ~= "", "native worker missing " .. name)
		return value
	end
	local dir, runId, seconds = textField "directory", textField "runId", fields.deadlineSeconds
	assert(type(seconds) == "number" and seconds > 0, "native worker requires a deadline")
	local deadline = os.clock() + seconds
	local launched, failure = Launch.open({
		place = textField "place",
		studioExecutable = textField "studioExecutable",
		mcpExecutable = textField "mcpExecutable",
		runSeconds = seconds,
		callSeconds = 30,
	}, dir, textField "place", textField "placeName", deadline)
	local owner = assert(launched, failure)
	local session = owner.session
	local function call(tool: string, args: { [string]: unknown }): unknown
		local r = session.call(tool, Wire.encode(args))
		assert(r.ok, r.detail)
		return r.result
	end
	local ok, reason = pcall(function()
		local id, runToken, runner = session.studio.id, Detached.tokenFor(runId), fields.runner == true
		local req = if runner
			then ("local RS=game:GetService('ReplicatedStorage') local s=RS:FindFirstChild(%q) if s then s:Destroy() end local h=Instance.new('StringValue') h.Name=%q h.Value=%q h.Parent=RS "):format(
				Detached.REQUEST,
				Detached.REQUEST,
				Detached.request(
					runId,
					if fields.players ~= nil then "Multiplayer" else textField "context",
					if type(fields.progressFile) == "string" then runToken else nil
				)
			)
			else ""
		local edit = Reply.texts(call("execute_luau", {
			studio_id = id,
			datamodel_type = "Edit",
			code = req
				.. ("game:GetService('ReplicatedStorage'):SetAttribute('VerifyRun',%q) return game:GetService('ReplicatedStorage'):GetAttribute('VerifyRun')"):format(
					runToken
				),
		}))
		assert(string.find(edit, runToken, 1, true) ~= nil, "Studio did not acknowledge run identity")
		if fields.identity ~= nil then
			local cfg = session.execute("Edit", Identity.source(Identity.read(fields.identity)))
			assert(cfg.ok, cfg.detail)
			assert(
				string.find(Reply.texts(cfg.result), "verify-studio-identity-ok", 1, true),
				"Studio did not acknowledge place identity"
			)
		end
		if type(fields.device) == "string" then
			Device.apply(session, fields.device)
		end
		if not runner then
			local logs = session.execute("Edit", Logs.install)
			assert(logs.ok, logs.detail)
		end
		local players, datamodel = fields.players, textField "context"
		local code = ""
		if type(players) == "number" then
			assert(Common.validPlayers(players), "Studio multiplayer supports 1 to 8 clients")
			if not runner then
				local src = ("game:GetService('ReplicatedStorage'):SetAttribute('VerifyRun',%q) local runId,progressToken=%q,%q local ok,res=pcall(function()\n%s\nend) game:GetService('StudioTestService'):EndTest(if ok then res else {error=tostring(res)})"):format(
					runToken,
					runId,
					runToken,
					textField "code"
				)
				call("execute_luau", {
					studio_id = id,
					datamodel_type = "Edit",
					code = ("local r=Instance.new('Script') r.Name='VerifyServer' r.Source=%q r.Parent=game:GetService('ServerScriptService')"):format(
						src
					),
				})
			end
			datamodel = "Edit"
			code = ("return game:GetService('StudioTestService'):ExecuteMultiplayerTestAsync(%d,{})"):format(players)
		else
			call("start_stop_play", { studio_id = id, is_start = true })
			local ready = session.ready(datamodel, 30)
			assert(ready.ok, "Studio " .. datamodel .. " datamodel did not start: " .. tostring(ready.detail))
			local pfx = ("assert(game:GetService('ReplicatedStorage'):GetAttribute('VerifyRun')==%q,'wrong Verify run') local runId,progressToken=%q,%q "):format(
				runToken,
				runId,
				runToken
			)
			code = pfx .. textField "code"
		end
		local outcome = Attach.runSession(session, {
			code = code,
			context = datamodel,
			progressFile = if type(fields.progressFile) == "string" then fields.progressFile else nil,
			finalCapture = fields.finalCapture == true,
			runner = runner and type(players) ~= "number",
		}, dir, runId)
		assert(outcome.status == "returned", outcome.detail)
		fs.writeStringToFile(dir .. "/report", Wire.encode(outcome.report))
	end)
	if fields.players ~= nil then
		pcall(
			session.execute,
			"Edit",
			"pcall(function() game:GetService('StudioTestService'):EndTest({}) end) return 'ended'"
		)
	end
	local cleanup = owner.close()
	fs.writeStringToFile(
		dir .. "/cleanup",
		json.serialize { terminated = cleanup.terminated, survivors = cleanup.survivors }
	)
	if not ok then
		if os.clock() >= deadline then
			process.exit(124)
		end
		error(reason, 0)
	end
end

local function run(options: Options): Core.BatchOutcome
	assert(options.identity == nil or options.attach == nil, "Studio identity requires a launched disposable Studio")
	assert(options.device == nil or options.attach == nil, "Studio device requires a launched disposable Studio")
	assert(options.device == nil or Device.valid(options.device), Device.INVALID)
	if options.identity ~= nil then
		Identity.read(options.identity)
	end
	if options.attach ~= nil then
		return Attach.run {
			attach = options.attach,
			code = options.code,
			context = options.context,
			players = options.players,
			finalCapture = options.finalCapture,
			deadlineSeconds = options.deadlineSeconds,
			directory = options.directory,
			progressFile = options.progressFile,
		}
	end
	local workerPath, place = options.worker, options.place
	assert(
		place ~= nil and workerPath ~= nil and place ~= "" and options.code ~= "" and workerPath ~= "",
		"Studio run requires place, code and worker"
	)
	if options.players ~= nil then
		assert(Common.validPlayers(options.players), "Studio requires one to eight clients")
		assert(options.context == nil or options.context == "Server", "multiplayer code runs on the server")
	end
	assert(not options.finalCapture or options.players == nil, "final capture requires a single active Studio client")
	local seconds = options.deadlineSeconds or 90
	assert(Common.positiveFinite(seconds), "Studio deadline must be finite and positive")
	local installed, missing = Install.locate()
	local studioExe = options.studioExecutable or if installed ~= nil then installed.studio else nil
	local mcpExe = options.mcpExecutable or if installed ~= nil then installed.mcp else nil
	if studioExe == nil or mcpExe == nil then
		return fault("Roblox Studio was not found: " .. tostring(missing))
	end
	local dir = Files.claimDirectory(options.directory or Files.temporary "verify-studio")
	local input, source = dir .. "/request", fs.readFileToString(place)
	local ext = assert(Launch.extension(source), "Studio launcher requires a Roblox XML or binary place")
	local placeName = Common.placeName(dir, ext)
	local placePath = dir .. "/" .. placeName
	fs.writeStringToFile(placePath, source)
	fs.writeStringToFile(
		input,
		json.serialize {
			finalCapture = options.finalCapture,
			players = options.players,
			directory = dir,
			identity = options.identity,
			device = options.device,
			runId = dir,
			place = placePath,
			placeName = placeName,
			code = options.code,
			runner = options.runner == true,
			context = options.context or "Server",
			deadlineSeconds = seconds,
			progressFile = options.progressFile,
			studioExecutable = studioExe,
			mcpExecutable = mcpExe,
		}
	)
	local before = Processes.snapshot()
	local result = Bounded.run({ "lute", "run", workerPath, input }, seconds + 1)
	local survivors = Processes.reap(before, { markers = { placeName } }).survivors
	local recorded = Processes.read(dir .. "/cleanup")
	if recorded ~= nil then
		table.move(recorded.survivors, 1, #recorded.survivors, #survivors + 1, survivors)
	end
	local leftover = Common.survivorNotice(survivors)
	if result.timedOut or result.exitcode == ExitStatus.TIMED_OUT then
		return fault("isolated Studio run exceeded its process deadline; diagnostics: " .. dir .. leftover, true)
	elseif not result.ok then
		return fault(result.stderr .. result.stdout .. "; diagnostics: " .. dir .. leftover)
	end
	local decoded, report = pcall(function()
		return Wire.decode(fs.readFileToString(dir .. "/report"))
	end)
	if not decoded then
		return fault("invalid or missing engine report: " .. tostring(report))
	end
	if #survivors > 0 and report.results[1] ~= nil then
		table.insert(report.results[1].limitations, leftover:sub(3))
	end
	return { status = "returned", report = report }
end

local function host(options: HostOptions): Core.Host
	return {
		name = "roblox-studio",
		capabilities = options.capabilities,
		environment = { runtime = "roblox-studio" },
		now = os.clock,
		runBatch = function(batch)
			return run {
				finalCapture = options.finalCapture,
				players = options.players,
				place = options.place,
				worker = options.worker,
				attach = options.attach,
				context = options.context,
				studioExecutable = options.studioExecutable,
				mcpExecutable = options.mcpExecutable,
				directory = options.directory,
				code = options.codeForBatch(batch),
				deadlineSeconds = batch.deadlineSeconds or options.deadlineSeconds,
			}
		end,
	}
end

return {
	run = run,
	worker = worker,
	host = host,
	attach = Attach.attach,
	checkpoints = Checkpoints.drive,
	launch = Launch.launch,
	processes = Processes.inventory,
}
