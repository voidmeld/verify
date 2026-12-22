--!strict

local json = require "@std/json"
local task = require "@std/task"
local Shape = require "../core/shape"
local Core = require "../core"
local Permission = require "./authorization"
local Bridge = require "./place-bridge"
local Detached = require "./studio-detached"
local Files = require "./files"
local Install = require "./studio-install"
local Mcp = require "./studio-mcp"
local Progress = require "./studio-progress"
local ProgressChannel = require "../roblox/progress-channel"
local Reply = require "./studio-reply"
local Wire = require "./wire"
local Logs = require "./studio-logs"

export type StudioInfo = { id: string, name: string, file: string? }

export type Request = {
	tool: string,
	argumentsJson: string,
	fields: { [string]: unknown },
	studioId: string?,
	bytes: string,
	digest: string,
}

export type Authorization = Permission.Authorization

export type Transport = {
	call: (tool: string, argumentsJson: string, deadline: number, replaySafe: boolean?) -> Mcp.Exchange,
	close: () -> (),
	reset: (() -> ())?,
}

export type Options = {
	authorize: (Request) -> Authorization,
	studioId: string?,
	match: ((StudioInfo) -> boolean)?,
	transport: Transport?,
	mcpExecutable: string?,
	directory: string?,
	mode: ("edit" | "play")?,
	callSeconds: number?,
	runSeconds: number?,
	cleanupSeconds: number?,
	now: (() -> number)?,
}

export type RefusalKind =
	"invalid"
	| "refused"
	| "unsent"
	| "possibly_sent"
	| "failed"
	| "absent"
	| "ambiguous"
	| "session_lost"

export type Refusal = {
	kind: RefusalKind,
	detail: string,
	candidates: { StudioInfo }?,
}

export type Response = {
	ok: boolean,
	delivery: "unsent" | "possibly_sent" | "answered",
	refused: boolean,
	expired: boolean,
	sessionLost: boolean?,
	detail: string?,
	result: unknown?,
	text: string?,
	artifact: Reply.Image?,
	video: Reply.Video?,
}

export type ReportResponse = { response: Response, report: Core.Report?, problem: string? }

export type CaptureOptions = { argumentsJson: string?, directory: string?, stem: string? }

export type VideoSave = { directory: string, stem: string }

export type Cleanup = { acknowledged: boolean, restored: boolean, mode: "edit" | "play", detail: string? }

export type Session = {
	studio: StudioInfo,
	studios: { StudioInfo },
	call: (tool: string, argumentsJson: string) -> Response,
	execute: (datamodel: string, code: string) -> Response,
	ready: (datamodel: string, seconds: number) -> Response,
	play: (start: boolean) -> Response,
	capture: (options: CaptureOptions?) -> Response,
	video: (start: boolean, save: VideoSave?) -> Response,
	console: () -> Response,
	report: (datamodel: string, code: string, runId: string, onPoll: (() -> ())?, runner: boolean?) -> ReportResponse,
	bridge: (context: string, text: string, deadlineSeconds: number?) -> Bridge.Outcome,
	close: () -> Cleanup,
}

export type RunOptions = {
	attach: Options,
	code: string,
	context: ("Server" | "Client")?,
	players: number?,
	finalCapture: boolean?,
	deadlineSeconds: number?,
	directory: string?,
	progressFile: string?,
}

local LIST = "list_roblox_studios"
local EXECUTE = "execute_luau"
local READY = "return 'verify-datamodel-ready'"
local PLAY = "start_stop_play"
local CAPTURE = "screen_capture"
local VIDEO = "video_capture"
local CONSOLE_READ = "get_console_output"
local DATAMODELS: { [string]: boolean } = { Edit = true, Server = true, Client = true }

local digest = Detached.digest

local checkedString = Shape.checkedString

local function unsent(detail: string, refused: boolean?, expired: boolean?): Response
	return {
		ok = false,
		delivery = "unsent",
		refused = refused == true,
		expired = expired == true,
		detail = detail,
	}
end

local function mcpTransport(executable: string, directory: string): Transport
	local connection = Mcp.connect(executable, directory, math.huge)
	return {
		call = function(tool, argumentsJson, deadline, replaySafe)
			local exchange = connection.callRaw(tool, argumentsJson, deadline, replaySafe)
			if exchange.lost == true then
				return {
					status = exchange.status,
					detail = "session_lost: " .. (exchange.detail or Mcp.EXITED),
					lost = true,
				}
			end
			return exchange
		end,
		close = connection.close,
		reset = connection.reset,
	}
end
local function discovered(text: string): { StudioInfo }
	local seen: { [string]: StudioInfo } = {}
	local function visit(value: unknown)
		if type(value) ~= "table" then
			return
		end
		local fields = Wire.record(value)
		local id, name, file = fields.id, fields.name, fields.file
		if type(id) == "string" and type(name) == "string" then
			if type(file) == "string" and file ~= "" then
				seen[id] = { id = id, name = file, file = file }
			else
				seen[id] = { id = id, name = name }
			end
		end
		for _, child in value do
			visit(child)
		end
	end
	visit(Wire.parse(text))
	local studios: { StudioInfo } = {}
	for _, studio in seen do
		table.insert(studios, studio)
	end
	table.sort(studios, function(left: StudioInfo, right: StudioInfo)
		return left.id < right.id
	end)
	return studios
end

local function refusalOf(kind: RefusalKind, detail: string): Refusal
	return { kind = kind, detail = detail, candidates = nil }
end

local function attach(options: Options): (Session?, Refusal?)
	if type(options) ~= "table" or type(options.authorize) ~= "function" then
		return nil, refusalOf("invalid", "attach requires an authorize hook; return { ok = true } to accept a request")
	end
	if options.studioId == nil and options.match == nil then
		return nil,
			refusalOf("invalid", "attach requires a studioId or a match predicate; it never picks a Studio implicitly")
	end
	if options.now ~= nil and options.transport == nil then
		return nil, refusalOf("invalid", "attach takes its clock from now only with a transport that shares that clock")
	end
	local callSeconds = options.callSeconds or 60
	local runSeconds = options.runSeconds or 300
	local cleanupSeconds = options.cleanupSeconds or 30
	for _, seconds in { callSeconds, runSeconds, cleanupSeconds } do
		if not (seconds > 0 and seconds < math.huge) then
			return nil, refusalOf("invalid", "attach deadlines must be finite and positive")
		end
	end
	local priorMode: "edit" | "play" = options.mode or "edit"
	local executable = options.mcpExecutable
	if options.transport == nil and executable == nil then
		local installed, missing = Install.locate()
		if installed == nil then
			return nil, refusalOf("failed", "the Studio MCP executable was not found: " .. tostring(missing))
		end
		executable = installed.mcp
	end
	local transport = options.transport
		or mcpTransport(
			checkedString(executable),
			options.directory or Files.claimDirectory(Files.temporary "verify-attach")
		)
	local clock = options.now or os.clock
	local runDeadline = clock() + runSeconds
	local studio: StudioInfo? = nil
	local playing: boolean? = if priorMode == "play" then true else false
	local closed: Cleanup? = nil

	local function dispatch(tool: string, argumentsJson: string, cleaning: boolean, replaySafe: boolean?): Response
		local decoded, fields = pcall(Wire.parse, argumentsJson)
		if not decoded or type(fields) ~= "table" then
			return unsent "request arguments are not a JSON object"
		end
		local record = Wire.record(fields)
		local target = studio
		if tool ~= LIST and (target == nil or record.studio_id ~= target.id) then
			return unsent "request does not target the attached Studio"
		end
		local now = clock()
		if not cleaning and now >= runDeadline then
			return unsent("run deadline expired before " .. tool, false, true)
		end
		local limit = if cleaning then now + cleanupSeconds else math.min(now + callSeconds, runDeadline)
		local bytes = '{"name":' .. json.serialize(tool) .. ',"arguments":' .. argumentsJson .. "}"
		local request: Request = {
			tool = tool,
			argumentsJson = argumentsJson,
			fields = record,
			studioId = if target ~= nil then target.id else nil,
			bytes = bytes,
			digest = digest(bytes),
		}
		local asked, verdict = pcall(options.authorize, request)
		if not asked then
			return unsent("authorize raised: " .. tostring(verdict), true)
		end
		local decision = verdict
		if type(decision) ~= "table" or decision.ok ~= true then
			return unsent(
				if type(decision) == "table" and decision.reason ~= nil then decision.reason else "request refused",
				true
			)
		end
		local slot: { done: boolean, exchange: Mcp.Exchange? } = { done = false, exchange = nil }
		task.spawn(function()
			local sent, value = pcall(transport.call, tool, argumentsJson, limit, replaySafe)
			slot.exchange = if sent
				then value
				else { status = "unanswered", detail = "transport raised: " .. tostring(value) }
			slot.done = true
		end)
		while not slot.done and clock() < limit do
			task.wait(0.005)
		end
		local exchange = slot.exchange
		if not slot.done or exchange == nil then
			pcall(transport.reset or transport.close)
			return {
				ok = false,
				delivery = "possibly_sent",
				refused = false,
				expired = true,
				detail = tool .. " exceeded its deadline; the request may have been applied",
			}
		end
		if exchange.status == "unsent" then
			local response = unsent(exchange.detail or "request was not sent")
			response.sessionLost = exchange.lost == true
			return response
		end
		if exchange.status == "unanswered" then
			return {
				ok = false,
				delivery = "possibly_sent",
				refused = false,
				expired = exchange.lost ~= true and clock() >= limit,
				sessionLost = exchange.lost == true,
				detail = (exchange.detail or "no answer") .. "; the request may have been applied",
			}
		end
		if exchange.detail ~= nil then
			return { ok = false, delivery = "answered", refused = false, expired = false, detail = exchange.detail }
		end
		local parsed, text = pcall(Reply.texts, exchange.result)
		local flagged = type(exchange.result) == "table" and Wire.record(exchange.result).isError == true
		return {
			ok = parsed and not flagged,
			delivery = "answered",
			refused = false,
			expired = false,
			detail = if not parsed then tostring(text) elseif flagged then text else nil,
			result = exchange.result,
			text = if parsed then text else nil,
		}
	end

	local function listed(): ({ StudioInfo }?, Refusal?)
		local response = dispatch(LIST, "{}", false)
		if not response.ok then
			local kind: RefusalKind = if response.refused
				then "refused"
				elseif response.sessionLost == true then "session_lost"
				elseif response.delivery == "unsent" then "unsent"
				elseif response.delivery == "possibly_sent" then "possibly_sent"
				else "failed"
			return nil, refusalOf(kind, response.detail or "Studio listing failed")
		end
		local parsed, studios = pcall(discovered, response.text or "")
		if not parsed then
			return nil, refusalOf("failed", "Studio listing was unreadable: " .. tostring(studios))
		end
		return studios, nil
	end

	local studios, listing = listed()
	if studios == nil then
		pcall(transport.close)
		return nil, listing
	end
	local matches: { StudioInfo } = {}
	for _, candidate in studios do
		if
			(options.studioId == nil or candidate.id == options.studioId)
			and (options.match == nil or options.match(candidate))
		then
			table.insert(matches, candidate)
		end
	end
	if #matches ~= 1 then
		pcall(transport.close)
		local refusal = refusalOf(
			if #matches == 0 then "absent" else "ambiguous",
			if #matches == 0
				then "no open Studio matches the requested target"
				else ("%d open Studios match the requested target; refusing to choose"):format(#matches)
		)
		refusal.candidates = if #matches == 0 then studios else matches
		return nil, refusal
	end
	local selected = matches[1]
	studio = selected

	local function argumentsFor(extra: string): string
		return '{"studio_id":' .. json.serialize(selected.id) .. extra .. "}"
	end

	local function call(tool: string, argumentsJson: string): Response
		return dispatch(tool, argumentsJson, false)
	end

	local function execute(datamodel: string, code: string, replaySafe: boolean?): Response
		if not DATAMODELS[datamodel] then
			return unsent("unknown datamodel " .. datamodel)
		end
		return dispatch(
			EXECUTE,
			argumentsFor(',"datamodel_type":' .. json.serialize(datamodel) .. ',"code":' .. json.serialize(code)),
			false,
			replaySafe
		)
	end

	local function ready(datamodel: string, seconds: number): Response
		local limit = clock() + seconds
		local response = execute(datamodel, READY, true)
		while not response.ok and response.delivery == "answered" and clock() < limit do
			task.wait(0.25)
			response = execute(datamodel, READY, true)
		end
		return response
	end

	local function toggle(start: boolean, cleaning: boolean): Response
		local response = dispatch(PLAY, argumentsFor(',"is_start":' .. tostring(start)), cleaning)
		if response.ok then
			playing = start
		elseif response.delivery == "possibly_sent" then
			playing = nil
		end
		return response
	end

	local function capture(captureOptions: CaptureOptions?): Response
		local settings: CaptureOptions = captureOptions or {}
		local arguments: string
		if settings.argumentsJson ~= nil then
			arguments = settings.argumentsJson
		else
			if playing == nil then
				return unsent "cannot capture while Studio play mode is unknown"
			end
			local model = if playing then "Client" else "Edit"
			arguments = argumentsFor(',"capture_id":"verify-capture","datamodel_type":"' .. model .. '"')
		end
		local response = dispatch(CAPTURE, arguments, false)
		if response.ok and settings.directory ~= nil then
			Files.ensureDirectory(settings.directory)
			local saved, image =
				pcall(Reply.saveCapture, response.result, settings.directory, settings.stem or "capture")
			if saved then
				response.artifact = image
			else
				response.ok = false
				response.detail = tostring(image)
			end
		end
		return response
	end

	local function video(start: boolean, save: VideoSave?): Response
		local response =
			dispatch(VIDEO, argumentsFor(',"datamodel_type":"Client","is_start":' .. tostring(start)), false)
		if response.ok and not start and save ~= nil then
			Files.ensureDirectory(save.directory)
			local saved, clip = pcall(Reply.saveVideo, response.text or "", save.directory, save.stem)
			if saved then
				response.video = clip
			else
				response.ok = false
				response.detail = tostring(clip)
			end
		end
		return response
	end

	local function console(): Response
		return dispatch(CONSOLE_READ, argumentsFor "", false)
	end

	local function report(
		datamodel: string,
		code: string,
		runId: string,
		onPoll: (() -> ())?,
		runner: boolean?
	): ReportResponse
		local last: Response? = nil
		local outcome = Detached.run {
			input = function(tool: string, actions: unknown): Detached.Reply
				local response =
					dispatch(tool, argumentsFor(',"datamodel_type":"Client","actions":' .. Wire.encode(actions)), false)
				return {
					ok = response.ok,
					detail = response.detail,
					lost = response.sessionLost == true,
					expired = response.expired,
				}
			end,
			execute = function(model: string, source: string, replaySafe: boolean?): Detached.Reply
				local response = execute(model, source, replaySafe)
				last = response
				return {
					ok = response.ok,
					text = response.text,
					detail = response.detail,
					lost = response.sessionLost == true,
					expired = response.expired,
				}
			end,
			datamodel = datamodel,
			code = code,
			runId = runId,
			deadline = runDeadline,
			now = clock,
			pollSeconds = if onPoll ~= nil then 1 else nil,
			onPoll = onPoll,
			runner = runner,
		}
		local answered = last
		local response: Response = if answered ~= nil
			then table.clone(answered)
			else unsent "the detached run sent nothing"
		if outcome.status ~= "done" then
			response.ok = false
			response.detail = outcome.detail
			response.expired = outcome.status == "timed_out"
			response.sessionLost = outcome.status == "session_lost"
			if response.delivery == "unsent" and not response.refused then
				response.delivery = "possibly_sent"
			end
			return { response = response, report = nil, problem = outcome.detail }
		end
		response.ok = true
		response.detail = nil
		response.text = outcome.text
		local parsed, found = pcall(Reply.report, outcome.text or "", runId)
		if not parsed then
			return { response = response, report = nil, problem = tostring(found) }
		end
		if found == nil then
			return {
				response = response,
				problem = "engine did not return the run-bound report envelope: " .. (outcome.text or ""):sub(1, 1000),
			}
		end
		return { response = response, report = found, problem = nil }
	end

	local function close(): Cleanup
		if closed ~= nil then
			return closed
		end
		local wanted = priorMode == "play"
		local outcome: Cleanup = { acknowledged = true, restored = true, mode = priorMode, detail = nil }
		if playing ~= wanted then
			local response = toggle(wanted, true)
			if not response.ok then
				outcome.acknowledged = false
				outcome.restored = false
				outcome.detail = response.detail or "restore failed"
			end
		end
		pcall(transport.close)
		closed = outcome
		return outcome
	end

	return {
		studio = selected,
		studios = studios,
		call = call,
		execute = function(datamodel: string, code: string): Response
			return execute(datamodel, code, nil)
		end,
		ready = ready,
		play = function(start: boolean): Response
			return toggle(start, false)
		end,
		capture = capture,
		video = video,
		console = console,
		report = report,
		bridge = function(context: string, text: string, deadlineSeconds: number?): Bridge.Outcome
			return Bridge.call {
				execute = function(model: string, source: string): Bridge.Reply
					local response = execute(model, source)
					return { ok = response.ok, text = response.text, detail = response.detail }
				end,
				context = context,
				text = text,
				deadlineSeconds = deadlineSeconds,
			}
		end,
		close = close,
	},
		nil
end

local function describe(label: string, response: Response): string
	return ("%s: %s (%s)"):format(label, response.detail or "failed", response.delivery)
end

export type SessionRun = {
	code: string,
	context: string?,
	progressFile: string?,
	finalCapture: boolean?,
	runner: boolean?,
}

local function runSession(opened: Session, options: SessionRun, directory: string, runId: string): Core.BatchOutcome
	if options.context ~= "Edit" and options.runner ~= true then
		for _, model in { "Server", "Client" } do
			local prepared = opened.execute(model, Logs.source)
			if not prepared.ok then
				return {
					status = if prepared.expired then "timed_out" else "faulted",
					detail = describe("install " .. model .. " logs", prepared),
				}
			end
		end
	end
	local token = string.format("%q", runId)
	local progressPath = options.progressFile
	local listening: Progress.Listener? = nil
	local injected = ""
	if progressPath ~= nil and progressPath ~= "" then
		local progressToken = Detached.tokenFor(runId)
		listening = Progress.listener(progressPath, runId, function(afterSequence: number): string
			local read =
				opened.execute(options.context or "Server", ProgressChannel.readPage(progressToken, afterSequence))
			if not read.ok or read.text == nil then
				error(describe("progress history read", read), 0)
			end
			return read.text
		end)
		injected = "local progressToken = " .. string.format("%q", assert(listening).token) .. "; "
	end
	local result = opened.report(
		options.context or "Server",
		"local runId = " .. token .. "; " .. injected .. options.code,
		runId,
		if listening ~= nil then (listening).poll else nil,
		options.runner
	)
	if listening ~= nil then
		(listening).finish()
	end
	if result.report == nil then
		return {
			status = if result.response.expired then "timed_out" else "faulted",
			detail = if result.response.ok then result.problem or "no report" else describe("execute", result.response),
		}
	end
	local found = result.report
	if options.finalCapture then
		local image = opened.capture { directory = directory, stem = "final" }
		local last = found.results[#found.results]
		if not image.ok or image.artifact == nil or last == nil then
			return { status = "faulted", detail = describe("capture", image) }
		end
		table.insert(last.artifacts, {
			name = "final Studio view",
			reference = image.artifact.reference,
			mediaType = image.artifact.mediaType,
		})
	end
	return { status = "returned", report = found }
end

local function run(options: RunOptions): Core.BatchOutcome
	if options.code == "" then
		return { status = "faulted", detail = "attached run requires code" }
	end
	local players = options.players
	if players ~= nil then
		if not (players >= 1 and players <= 8 and players % 1 == 0) then
			return { status = "faulted", detail = "Studio requires one to eight clients" }
		end
		if options.attach.mode == "play" or options.context == "Client" or options.finalCapture then
			return {
				status = "faulted",
				detail = "attached multiplayer requires Edit mode, server code and no final capture",
			}
		end
		if options.progressFile ~= nil and options.progressFile ~= "" then
			return { status = "faulted", detail = "attached multiplayer cannot poll server progress from Edit" }
		end
	end
	local seconds = options.deadlineSeconds or options.attach.runSeconds or 90
	if not (seconds > 0 and seconds < math.huge) then
		return { status = "faulted", detail = "Studio deadline must be finite and positive" }
	end
	local directory = Files.claimDirectory(options.directory or Files.temporary "verify-studio-attach")
	local settings = table.clone(options.attach)
	settings.runSeconds = seconds
	settings.directory = settings.directory or directory
	local session, refusal = attach(settings)
	if session == nil then
		local why = refusal
		assert(why ~= nil)
		return { status = "faulted", detail = ("attach %s: %s"):format(why.kind, why.detail) }
	end
	local opened = session
	local outcome: Core.BatchOutcome = { status = "faulted", detail = "attached run did not complete" }
	local body, thrown: unknown = pcall(function()
		if players ~= nil then
			local source = string.format(
				[[
local runId = %q
local service = game:GetService("StudioTestService")
task.delay(%s, function() service:EndTest({error = "multiplayer server deadline expired"}) end)
local ok, result = pcall(function()
%s
end)
service:EndTest(if ok then result else {error = tostring(result)})
]],
				directory,
				tostring(seconds),
				options.code
			)
			local code = string.format(
				[[
%s
local runner = Instance.new("Script")
runner.Name = "VerifyServer"
runner.Source = %q
runner.Parent = game:GetService("ServerScriptService")
local ok, result = pcall(function()
	return game:GetService("StudioTestService"):ExecuteMultiplayerTestAsync(%d, {})
end)
runner:Destroy()
for _, collector in created do collector:Destroy() end
assert(ok, result)
return result
]],
				Logs.installTemporary,
				source,
				players
			)
			outcome = runSession(opened, { code = code, context = "Edit" }, directory, directory)
			return
		end
		if (options.attach.mode or "edit") ~= "play" then
			local started = opened.play(true)
			if not started.ok then
				local failed: Core.BatchOutcome = {
					status = if started.expired then "timed_out" else "faulted",
					detail = describe("start play", started),
				}
				outcome = failed
				return
			end
		end
		local sessionOptions: SessionRun = {
			code = options.code,
			context = options.context,
			progressFile = options.progressFile,
			finalCapture = options.finalCapture,
		}
		outcome = runSession(opened, sessionOptions, directory, directory)
	end)
	if not body then
		local failed: Core.BatchOutcome = { status = "faulted", detail = "attached run raised: " .. tostring(thrown) }
		outcome = failed
	end
	local cleanup = opened.close()
	if not cleanup.acknowledged then
		local failed: Core.BatchOutcome = {
			status = "faulted",
			detail = "Studio cleanup was not acknowledged: "
				.. (cleanup.detail or "unknown")
				.. "; the attached Studio may still be in play",
		}
		outcome = failed
	end
	return outcome
end

return {
	attach = attach,
	runSession = runSession,
	run = run,
	digest = digest,
	transport = mcpTransport,
	discovered = discovered,
}
