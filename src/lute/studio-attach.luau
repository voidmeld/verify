--!strict

local json = require "@std/json"
local task = require "@std/task"
local Core = require "../core"
local Shape = require "../core/shape"
local ProgressChannel = require "../roblox/progress-channel"
local Permission = require "./authorization"
local Files = require "./files"
local Bridge = require "./place-bridge"
local Common = require "./studio-common"
local Detached = require "./studio-detached"
local Install = require "./studio-install"
local Logs = require "./studio-logs"
local Mcp = require "./studio-mcp"
local Progress = require "./studio-progress"
local Reply = require "./studio-reply"
local Wire = require "./wire"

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
export type Refusal = { kind: RefusalKind, detail: string, candidates: { StudioInfo }? }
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
export type SessionRun = {
	code: string,
	context: string?,
	progressFile: string?,
	finalCapture: boolean?,
	runner: boolean?,
}

local DATAMODELS: { [string]: boolean } = { Edit = true, Server = true, Client = true }
local digest, describe, fault = Detached.digest, Common.describe, Common.fault

local function failReply(
	delivery: "unsent" | "possibly_sent" | "answered",
	detail: string,
	refused: boolean?,
	expired: boolean?,
	sessionLost: boolean?
): Response
	return {
		ok = false,
		delivery = delivery,
		refused = refused == true,
		expired = expired == true,
		sessionLost = sessionLost,
		detail = detail,
	}
end

local function unsent(detail: string, refused: boolean?, expired: boolean?): Response
	return failReply("unsent", detail, refused, expired)
end

local function refusalOf(kind: RefusalKind, detail: string, candidates: { StudioInfo }?): Refusal
	return { kind = kind, detail = detail, candidates = candidates }
end

local function mcpTransport(executable: string, directory: string): Transport
	local conn = Mcp.connect(executable, directory, math.huge)
	return {
		call = function(tool, argumentsJson, deadline, replaySafe)
			local ex = conn.callRaw(tool, argumentsJson, deadline, replaySafe)
			return if ex.lost == true
				then { status = ex.status, detail = "session_lost: " .. (ex.detail or Mcp.EXITED), lost = true }
				else ex
		end,
		close = conn.close,
		reset = conn.reset,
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
			seen[id] = if type(file) == "string" and file ~= ""
				then { id = id, name = file, file = file }
				else { id = id, name = name }
		end
		for _, child in value do
			visit(child)
		end
	end
	visit(Wire.parse(text))
	local studios: { StudioInfo } = {}
	for _, s in seen do
		table.insert(studios, s)
	end
	table.sort(studios, function(a: StudioInfo, b: StudioInfo)
		return a.id < b.id
	end)
	return studios
end

local function attach(options: Options): (Session?, Refusal?)
	if type(options) ~= "table" or type(options.authorize) ~= "function" then
		return nil, refusalOf("invalid", "attach requires an authorize hook; return { ok = true } to accept a request")
	elseif options.studioId == nil and options.match == nil then
		return nil,
			refusalOf("invalid", "attach requires a studioId or a match predicate; it never picks a Studio implicitly")
	elseif options.now ~= nil and options.transport == nil then
		return nil, refusalOf("invalid", "attach takes its clock from now only with a transport that shares that clock")
	end
	local callSecs, runSecs, cleanSecs =
		options.callSeconds or 60, options.runSeconds or 300, options.cleanupSeconds or 30
	if
		not (Common.positiveFinite(callSecs) and Common.positiveFinite(runSecs) and Common.positiveFinite(cleanSecs))
	then
		return nil, refusalOf("invalid", "attach deadlines must be finite and positive")
	end
	local priorMode: "edit" | "play" = options.mode or "edit"
	local exe = options.mcpExecutable
	if options.transport == nil and exe == nil then
		local installed, missing = Install.locate()
		if installed == nil then
			return nil, refusalOf("failed", "the Studio MCP executable was not found: " .. tostring(missing))
		end
		exe = installed.mcp
	end
	local transport = options.transport
		or mcpTransport(
			Shape.checkedString(exe),
			options.directory or Files.claimDirectory(Files.temporary "verify-attach")
		)
	local clock = options.now or os.clock
	local runDeadline = clock() + runSecs
	local studio: StudioInfo?, playing: boolean?, closed: Cleanup? = nil, priorMode == "play", nil

	local function dispatch(tool: string, argumentsJson: string, cleaning: boolean, replaySafe: boolean?): Response
		local record = Common.parseRecord(argumentsJson)
		if record == nil then
			return unsent "request arguments are not a JSON object"
		end
		local target = studio
		if tool ~= "list_roblox_studios" and (target == nil or record.studio_id ~= target.id) then
			return unsent "request does not target the attached Studio"
		end
		local now = clock()
		if not cleaning and now >= runDeadline then
			return unsent("run deadline expired before " .. tool, false, true)
		end
		local limit = if cleaning then now + cleanSecs else math.min(now + callSecs, runDeadline)
		local bytes = '{"name":' .. json.serialize(tool) .. ',"arguments":' .. argumentsJson .. "}"
		local asked, verdict = pcall(options.authorize, {
			tool = tool,
			argumentsJson = argumentsJson,
			fields = record,
			studioId = if target ~= nil then target.id else nil,
			bytes = bytes,
			digest = digest(bytes),
		})
		if not asked then
			return unsent("authorize raised: " .. tostring(verdict), true)
		elseif type(verdict) ~= "table" or verdict.ok ~= true then
			return unsent(
				if type(verdict) == "table" and verdict.reason ~= nil then verdict.reason else "request refused",
				true
			)
		end
		local slot: { done: boolean, exchange: Mcp.Exchange? } = { done = false, exchange = nil }
		task.spawn(function()
			local sent, val = pcall(transport.call, tool, argumentsJson, limit, replaySafe)
			slot.exchange = if sent
				then val
				else { status = "unanswered", detail = "transport raised: " .. tostring(val) }
			slot.done = true
		end)
		while not slot.done and clock() < limit do
			task.wait(0.005)
		end
		local ex = slot.exchange
		if not slot.done or ex == nil then
			pcall(transport.reset or transport.close)
			return failReply(
				"possibly_sent",
				tool .. " exceeded its deadline; the request may have been applied",
				false,
				true
			)
		elseif ex.status == "unsent" then
			return failReply("unsent", ex.detail or "request was not sent", false, false, ex.lost == true)
		elseif ex.status == "unanswered" then
			return failReply(
				"possibly_sent",
				(ex.detail or "no answer") .. "; the request may have been applied",
				false,
				ex.lost ~= true and clock() >= limit,
				ex.lost == true
			)
		elseif ex.detail ~= nil then
			return failReply("answered", ex.detail)
		end
		local parsed, text = pcall(Reply.texts, ex.result)
		local flagged = type(ex.result) == "table" and Wire.record(ex.result).isError == true
		return {
			ok = parsed and not flagged,
			delivery = "answered",
			refused = false,
			expired = false,
			detail = if not parsed then tostring(text) elseif flagged then text else nil,
			result = ex.result,
			text = if parsed then text else nil,
		}
	end

	local listReply = dispatch("list_roblox_studios", "{}", false)
	if not listReply.ok then
		pcall(transport.close)
		local kind: RefusalKind = if listReply.refused
			then "refused"
			elseif listReply.sessionLost == true then "session_lost"
			elseif listReply.delivery == "unsent" then "unsent"
			elseif listReply.delivery == "possibly_sent" then "possibly_sent"
			else "failed"
		return nil, refusalOf(kind, listReply.detail or "Studio listing failed")
	end
	local parsed, studios = pcall(discovered, listReply.text or "")
	if not parsed then
		pcall(transport.close)
		return nil, refusalOf("failed", "Studio listing was unreadable: " .. tostring(studios))
	end
	local matches: { StudioInfo } = {}
	for _, c in studios do
		if (options.studioId == nil or c.id == options.studioId) and (options.match == nil or options.match(c)) then
			table.insert(matches, c)
		end
	end
	if #matches ~= 1 then
		pcall(transport.close)
		local empty = #matches == 0
		return nil,
			refusalOf(
				if empty then "absent" else "ambiguous",
				if empty
					then "no open Studio matches the requested target"
					else ("%d open Studios match the requested target; refusing to choose"):format(#matches),
				if empty then studios else matches
			)
	end
	local selected = matches[1]
	studio = selected
	local idPrefix = '{"studio_id":' .. json.serialize(selected.id)

	local function argsFor(extra: string): string
		return idPrefix .. extra .. "}"
	end

	local function execute(datamodel: string, code: string, replaySafe: boolean?): Response
		if not DATAMODELS[datamodel] then
			return unsent("unknown datamodel " .. datamodel)
		end
		return dispatch(
			"execute_luau",
			argsFor(',"datamodel_type":' .. json.serialize(datamodel) .. ',"code":' .. json.serialize(code)),
			false,
			replaySafe
		)
	end

	local function toggle(start: boolean, cleaning: boolean): Response
		local r = dispatch("start_stop_play", argsFor(',"is_start":' .. tostring(start)), cleaning)
		if r.ok then
			playing = start
		elseif r.delivery == "possibly_sent" then
			playing = nil
		end
		return r
	end

	local function capture(opts: CaptureOptions?): Response
		local settings: CaptureOptions = opts or {}
		local args: string
		if settings.argumentsJson ~= nil then
			args = settings.argumentsJson
		else
			if playing == nil then
				return unsent "cannot capture while Studio play mode is unknown"
			end
			args = argsFor(
				',"capture_id":"verify-capture","datamodel_type":"' .. (if playing then "Client" else "Edit") .. '"'
			)
		end
		local r = dispatch("screen_capture", args, false)
		if r.ok and settings.directory ~= nil then
			Files.ensureDirectory(settings.directory)
			local saved, img = pcall(Reply.saveCapture, r.result, settings.directory, settings.stem or "capture")
			if saved then
				r.artifact = img
			else
				r.ok, r.detail = false, tostring(img)
			end
		end
		return r
	end

	local function video(start: boolean, save: VideoSave?): Response
		local r = dispatch("video_capture", argsFor(',"datamodel_type":"Client","is_start":' .. tostring(start)), false)
		if r.ok and not start and save ~= nil then
			Files.ensureDirectory(save.directory)
			local saved, clip = pcall(Reply.saveVideo, r.text or "", save.directory, save.stem)
			if saved then
				r.video = clip
			else
				r.ok, r.detail = false, tostring(clip)
			end
		end
		return r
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
				local r =
					dispatch(tool, argsFor(',"datamodel_type":"Client","actions":' .. Wire.encode(actions)), false)
				return { ok = r.ok, detail = r.detail, lost = r.sessionLost == true, expired = r.expired }
			end,
			execute = function(model: string, source: string, replaySafe: boolean?): Detached.Reply
				local r = execute(model, source, replaySafe)
				last = r
				return { ok = r.ok, text = r.text, detail = r.detail, lost = r.sessionLost == true, expired = r.expired }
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
		local r: Response = last or unsent "the detached run sent nothing"
		if outcome.status ~= "done" then
			r.ok, r.detail, r.expired, r.sessionLost =
				false, outcome.detail, outcome.status == "timed_out", outcome.status == "session_lost"
			if r.delivery == "unsent" and not r.refused then
				r.delivery = "possibly_sent"
			end
			return { response = r, report = nil, problem = outcome.detail }
		end
		r.ok, r.detail, r.text = true, nil, outcome.text
		local okReport, found = pcall(Reply.report, outcome.text or "", runId)
		if not okReport then
			return { response = r, report = nil, problem = tostring(found) }
		elseif found == nil then
			return {
				response = r,
				problem = "engine did not return the run-bound report envelope: " .. (outcome.text or ""):sub(1, 1000),
			}
		end
		return { response = r, report = found, problem = nil }
	end

	local function close(): Cleanup
		if closed ~= nil then
			return closed
		end
		local wanted = priorMode == "play"
		local out: Cleanup = { acknowledged = true, restored = true, mode = priorMode, detail = nil }
		if playing ~= wanted then
			local r = toggle(wanted, true)
			if not r.ok then
				out.acknowledged, out.restored, out.detail = false, false, r.detail or "restore failed"
			end
		end
		pcall(transport.close)
		closed = out
		return out
	end

	return {
		studio = selected,
		studios = studios,
		call = function(tool: string, argumentsJson: string): Response
			return dispatch(tool, argumentsJson, false)
		end,
		execute = function(datamodel: string, code: string): Response
			return execute(datamodel, code, nil)
		end,
		ready = function(datamodel: string, seconds: number): Response
			local limit = clock() + seconds
			local r = execute(datamodel, "return 'verify-datamodel-ready'", true)
			while not r.ok and r.delivery == "answered" and clock() < limit do
				task.wait(0.25)
				r = execute(datamodel, "return 'verify-datamodel-ready'", true)
			end
			return r
		end,
		play = function(start: boolean): Response
			return toggle(start, false)
		end,
		capture = capture,
		video = video,
		console = function(): Response
			return dispatch("get_console_output", argsFor "", false)
		end,
		report = report,
		bridge = function(context: string, text: string, deadlineSeconds: number?): Bridge.Outcome
			return Bridge.call {
				execute = function(model: string, source: string): Bridge.Reply
					local r = execute(model, source)
					return { ok = r.ok, text = r.text, detail = r.detail }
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

local function runSession(opened: Session, options: SessionRun, directory: string, runId: string): Core.BatchOutcome
	if options.context ~= "Edit" and options.runner ~= true then
		local function installLog(model: string): Core.BatchOutcome?
			local p = opened.execute(model, Logs.source)
			return if p.ok then nil else fault(describe("install " .. model .. " logs", p), p.expired)
		end
		local failed = installLog "Server" or installLog "Client"
		if failed ~= nil then
			return failed
		end
	end
	local progressPath, listening: Progress.Listener?, injected = options.progressFile, nil, ""
	if progressPath ~= nil and progressPath ~= "" then
		local pToken = Detached.tokenFor(runId)
		local listener = Progress.listener(progressPath, runId, function(afterSeq: number): string
			local read = opened.execute(options.context or "Server", ProgressChannel.readPage(pToken, afterSeq))
			if not read.ok or read.text == nil then
				error(describe("progress history read", read), 0)
			end
			return read.text
		end)
		listening = listener
		injected = "local progressToken = " .. string.format("%q", listener.token) .. "; "
	end
	local result = opened.report(
		options.context or "Server",
		"local runId = " .. string.format("%q", runId) .. "; " .. injected .. options.code,
		runId,
		if listening ~= nil then listening.poll else nil,
		options.runner
	)
	if listening ~= nil then
		listening.finish()
	end
	local found = result.report
	if found == nil then
		return fault(
			if result.response.ok then result.problem or "no report" else describe("execute", result.response),
			result.response.expired
		)
	end
	if options.finalCapture then
		local img = opened.capture { directory = directory, stem = "final" }
		local last = found.results[#found.results]
		if not img.ok or img.artifact == nil or last == nil then
			return fault(describe("capture", img))
		end
		table.insert(
			last.artifacts,
			{ name = "final Studio view", reference = img.artifact.reference, mediaType = img.artifact.mediaType }
		)
	end
	return { status = "returned", report = found }
end

local function run(options: RunOptions): Core.BatchOutcome
	if options.code == "" then
		return fault "attached run requires code"
	end
	local players = options.players
	if players ~= nil then
		if not Common.validPlayers(players) then
			return fault "Studio requires one to eight clients"
		elseif options.attach.mode == "play" or options.context == "Client" or options.finalCapture then
			return fault "attached multiplayer requires Edit mode, server code and no final capture"
		elseif options.progressFile ~= nil and options.progressFile ~= "" then
			return fault "attached multiplayer cannot poll server progress from Edit"
		end
	end
	local seconds = options.deadlineSeconds or options.attach.runSeconds or 90
	if not Common.positiveFinite(seconds) then
		return fault "Studio deadline must be finite and positive"
	end
	local dir = Files.claimDirectory(options.directory or Files.temporary "verify-studio-attach")
	local settings = table.clone(options.attach)
	settings.runSeconds, settings.directory = seconds, settings.directory or dir
	local session, refusal = attach(settings)
	if session == nil then
		local why = assert(refusal)
		return fault(("attach %s: %s"):format(why.kind, why.detail))
	end
	local outcome: Core.BatchOutcome = fault "attached run did not complete"
	local body, thrown: unknown = pcall(function()
		if players ~= nil then
			local srcFmt =
				"local runId=%q local s=game:GetService('StudioTestService') task.delay(%s,function() s:EndTest({error='multiplayer server deadline expired'}) end) local ok,res=pcall(function()\n%s\nend) s:EndTest(if ok then res else {error=tostring(res)})"
			local codeFmt =
				"%s\nlocal r=Instance.new('Script') r.Name='VerifyServer' r.Source=%q r.Parent=game:GetService('ServerScriptService') local ok,res=pcall(function() return game:GetService('StudioTestService'):ExecuteMultiplayerTestAsync(%d,{}) end) r:Destroy() for _,c in created do c:Destroy() end assert(ok,res) return res"
			outcome = runSession(session, {
				code = codeFmt:format(
					Logs.installTemporary,
					srcFmt:format(dir, tostring(seconds), options.code),
					players
				),
				context = "Edit",
			}, dir, dir)
			return
		end
		if (options.attach.mode or "edit") ~= "play" then
			local started = session.play(true)
			if not started.ok then
				outcome = fault(describe("start play", started), started.expired)
				return
			end
		end
		outcome = runSession(session, {
			code = options.code,
			context = options.context,
			progressFile = options.progressFile,
			finalCapture = options.finalCapture,
		}, dir, dir)
	end)
	if not body then
		outcome = fault("attached run raised: " .. tostring(thrown))
	end
	local cleanup = session.close()
	if not cleanup.acknowledged then
		outcome = fault(
			"Studio cleanup was not acknowledged: "
				.. (cleanup.detail or "unknown")
				.. "; the attached Studio may still be in play"
		)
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
