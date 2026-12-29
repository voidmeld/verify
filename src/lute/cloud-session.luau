--!strict

local json = require "@std/json"
local Core = require "../core"
local Channel = require "../roblox/report-channel"
local Request = require "./cloud-request"
local Wire = require "./wire"

type Config = Request.Config
type Place = Request.Place
type Exchange = Request.Exchange
type OutcomeStatus = "returned" | "faulted" | "timed_out" | "refused"
export type Binding = "run" | "caller"
export type Delivery = "unsent" | "possibly_sent" | "answered"
export type Timing = { submitSeconds: number?, pollSeconds: number, totalSeconds: number, polls: number }
export type Handle = Place & {
	path: string,
	runId: string,
	universeId: string,
	binding: Binding?,
	enableBinaryOutput: boolean?,
}
type BaseResult = { delivery: Delivery, runId: string, state: string?, handle: Handle?, detail: string? }
export type ExecResult = BaseResult & {
	status: OutcomeStatus,
	binaryOutput: string?,
	logs: string,
	diagnostics: { string },
	timing: Timing,
}
export type Outcome = ExecResult & {
	passed: boolean,
	binding: Binding,
	report: Core.Report?,
	results: { unknown }?,
	task: { [string]: unknown }?,
}
export type TaskInput = { code: string, runId: string, binaryInput: string?, enableBinaryOutput: boolean? }
export type RunInput = TaskInput & { requires: { string }?, binding: Binding?, timeoutSeconds: number? }
export type Submission = BaseResult & {
	status: "submitted" | "faulted" | "timed_out" | "refused",
	binding: Binding,
	task: { [string]: unknown }?,
}
export type LogsOutcome = { ok: boolean, text: string, delivery: Delivery, diagnostics: { string } }
export type Session = {
	run: (input: RunInput) -> Outcome,
	submit: (input: RunInput) -> Submission,
	poll: (handle: Handle) -> Outcome,
	logs: (handle: Handle) -> LogsOutcome,
	reconcile: (handle: Handle) -> Outcome,
}

local API, send, callFor, okHttp = Request.API, Request.send, Request.callFor, Request.okHttp
local httpDetail, decoded, inputPath, transfer =
	Request.httpDetail, Request.decoded, Request.inputPath, Request.transfer
local TERMINAL: { [string]: boolean } = { COMPLETE = true, FAILED = true, CANCELLED = true }
local UNSUPPORTED_NAMES: { string } = {
	"native-physics",
	"native-multiplayer",
	"native-input",
	"native-replication",
	"native-rendering",
	"native-audio",
	"place-scripts",
	"joined-clients",
	"capture",
	"judgment",
}
local HEX4 = "%x%x%x%x"
local UUID_PAT = "^" .. HEX4 .. HEX4 .. ("%-" .. HEX4):rep(3) .. "%-" .. HEX4 .. HEX4 .. HEX4 .. "$"

local function unsupported(cap: string): boolean
	return table.find(UNSUPPORTED_NAMES, cap) ~= nil or string.sub(cap, 1, 13) == "action:input."
end
local function refusedCapabilities(required: { string }?): { string }
	local found: { string }, seen: { [string]: boolean } = {}, {}
	for _, cap in required or {} do
		if not seen[cap] and unsupported(cap) then
			seen[cap] = true
			found[#found + 1] = cap
		end
	end
	table.sort(found)
	return found
end
local function canonicalTaskPath(v: unknown, u: string, p: string, ver: string): boolean
	if type(v) ~= "string" or #v > 256 then
		return false
	end
	local pre = ("universes/%s/places/%s/versions/%s/luau-execution-sessions/"):format(u, p, ver)
	if string.sub(v, 1, #pre) ~= pre then
		return false
	end
	local s, t = string.match(string.sub(v, #pre + 1), "^([^/]+)/tasks/([^/]+)$")
	return s ~= nil and t == s and string.match(s, UUID_PAT) ~= nil
end
local function note(list: { string }, msg: string)
	if #list < 50 then
		list[#list + 1] = msg
	end
end
local function outcomeOf(
	runId: string,
	status: OutcomeStatus,
	delivery: Delivery,
	binding: Binding?,
	detail: string?,
	handle: Handle?,
	state: string?,
	diagnostics: { string }?,
	timing: Timing?
): Outcome
	return {
		status = status,
		passed = false,
		delivery = delivery,
		runId = runId,
		binding = binding or "run",
		state = state,
		handle = handle,
		detail = detail,
		logs = "",
		diagnostics = diagnostics or {},
		timing = timing or { pollSeconds = 0, totalSeconds = 0, polls = 0 },
	}
end
local function encChar(ch: string): string
	return ("%%%02X"):format(string.byte(ch))
end
local function collectLogs(c: Config, handle: Handle, diagnostics: { string }): string
	local lines: { string }, token: string?, spent: { [string]: boolean } = {}, nil, {}
	local base = API .. handle.path .. "/logs"
	for _ = 1, c.logPages do
		local url = if token then base .. "?pageToken=" .. (string.gsub(token, "[^%w%-%._~]", encChar)) else base
		local ex = send(c, callFor(c, "logs", "GET", url, nil, handle.path), c.reqSec).exchange
		if not okHttp(ex) then
			note(diagnostics, "logs unavailable: " .. (ex.detail or httpDetail("logs", ex)))
			break
		end
		local page = decoded(ex)
		if not page then
			note(diagnostics, "logs response was not a JSON object")
			break
		end
		if type(page.luauExecutionSessionTaskLogs) == "table" then
			for _, chunk in page.luauExecutionSessionTaskLogs do
				local msgs = if type(chunk) == "table" then Wire.record(chunk).messages else nil
				if type(msgs) == "table" then
					for _, msg in msgs do
						if type(msg) == "string" then
							lines[#lines + 1] = msg
						end
					end
				end
			end
		end
		local nxt = page.nextPageToken
		if type(nxt) ~= "string" or nxt == "" or spent[nxt] then
			break
		end
		spent[nxt], token = true, nxt
	end
	local text = table.concat(lines, "\n")
	if #text > c.logBytes then
		note(diagnostics, ("logs truncated to the last %d bytes"):format(c.logBytes))
		text = string.sub(text, -c.logBytes)
	end
	return text
end
local function boundReport(results: unknown, runId: string): (Core.Report?, string?)
	local matched: { Core.Report }, foreign, problem: string? = {}, 0, nil
	local function visit(v: unknown)
		if type(v) == "string" then
			local ok, inner = pcall(Wire.parse, v)
			if ok then
				visit(inner)
			end
		elseif type(v) == "table" then
			local obj = Wire.record(v)
			if obj.runId ~= nil then
				if obj.runId == runId then
					local ok, rep = pcall(Channel.receive, v, runId)
					if ok then
						matched[#matched + 1] = rep
					else
						problem = "the run-bound envelope is not a valid report: " .. tostring(rep)
					end
				else
					foreign += 1
				end
				return
			end
			for _, child in v do
				visit(child)
			end
		end
	end
	visit(results)
	if #matched == 1 then
		return matched[1], nil
	end
	return nil,
		if #matched > 1
			then "the task returned several reports bound to this run id"
			elseif problem then problem
			elseif
				foreign > 0
			then "the task returned a report bound to a different run id; it is not this run's evidence"
			else "the task returned no run-bound report envelope"
end
local function finish(
	c: Config,
	handle: Handle,
	delivery: Delivery,
	term: { [string]: unknown },
	diag: { string },
	collect: boolean
): Outcome
	local binding: Binding, state, binOut: string? = handle.binding or "run", term.state, nil
	assert(type(state) == "string")
	local results = if type(term.output) == "table" then Wire.record(term.output).results else nil
	local function done(status: OutcomeStatus, detail: string?, report: Core.Report?): Outcome
		local passed = binding == "run"
			and status == "returned"
			and report ~= nil
			and report.total > 0
			and report.passed == report.total
		local out = outcomeOf(handle.runId, status, delivery, binding, detail, handle, state, diag)
		out.passed, out.report, out.binaryOutput, out.task = passed, report, binOut, term
		out.results = if type(results) == "table" then Wire.array(results) else nil
		out.logs = if collect and (not c.reserve or not passed) then collectLogs(c, handle, diag) else ""
		return out
	end
	if state ~= "COMPLETE" then
		local rec = if type(term.error) == "table" then Wire.record(term.error) else nil
		local txt = if rec
			then ("%s: %s"):format(tostring(rec.code or "ERROR"), tostring(rec.message or ""))
			else "task ended " .. state
		return done("faulted", "task " .. state .. ": " .. txt, nil)
	end
	if handle.enableBinaryOutput then
		local bytes, err = transfer(c, term.binaryOutputUri, nil)
		if not bytes then
			return done("faulted", err, nil)
		end
		binOut = bytes
	end
	if binding == "caller" then
		return done("returned", nil, nil)
	end
	local report, err = boundReport(results, handle.runId)
	return if report then done("returned", nil, report) else done("faulted", err, nil)
end
local function watch(c: Config, handle: Handle, delivery: Delivery, collect: boolean): Outcome
	local diag: { string }, started, state: string?, attempts = {}, c.now(), nil, 0
	local limit, pollUrl = started + c.pollSec, API .. handle.path
	local function timing(): Timing
		local e = c.now() - started
		return { submitSeconds = nil, pollSeconds = e, totalSeconds = e, polls = attempts }
	end
	local function stopped(status: "faulted" | "timed_out" | "refused", detail: string): Outcome
		return outcomeOf(handle.runId, status, delivery, handle.binding, detail, handle, state, diag, timing())
	end
	while true do
		local rem = limit - c.now()
		if rem <= 0 then
			return stopped(
				"timed_out",
				("local poll deadline reached after %d polls; the task was not cancelled and may still be running or complete; reconcile %s instead of resubmitting"):format(
					attempts,
					handle.path
				)
			)
		end
		attempts += 1
		local sent = send(c, callFor(c, "poll", "GET", pollUrl, nil, handle.path), math.min(c.reqSec, rem), limit)
		local ex = sent.exchange
		if sent.refused then
			return stopped("faulted", "poll refused by authorize: " .. (ex.detail or "refused"))
		elseif okHttp(ex) then
			local cur = decoded(ex)
			if not cur or type(cur.state) ~= "string" then
				return stopped("faulted", "task poll response is not a task with a state")
			elseif cur.path ~= handle.path then
				return stopped("faulted", "task poll answered for a different task path")
			end
			state = cur.state
			if TERMINAL[cur.state] then
				local out = finish(c, handle, delivery, cur, diag, collect)
				out.timing = timing()
				return out
			end
		elseif ex.status == "answered" then
			local code = ex.httpStatus
			note(diag, httpDetail("poll " .. attempts, ex))
			if c.reserve or (code ~= 429 and code ~= nil and code < 500 and code ~= 408) then
				return stopped("faulted", httpDetail("poll", ex))
			end
		elseif c.reserve and c.now() < limit then
			return stopped("faulted", ex.detail or ex.status)
		else
			note(diag, ("poll %d: %s"):format(attempts, ex.detail or ex.status))
		end
		c.sleep(math.max(0.001, math.min(c.intSec, limit - c.now())))
	end
end
local function createSession(c: Config): Session
	local u, p, v = c.conn.universeId, c.placeId, c.versionId
	local submitUrl = ("%suniverses/%s/places/%s/versions/%s/luau-execution-session-tasks"):format(API, u, p, v)
	local function submit(input: RunInput): Submission
		local isTbl = type(input) == "table"
		local binding: Binding = if isTbl and input.binding == "caller" then "caller" else "run"
		local runId = if isTbl and type(input.runId) == "string" then input.runId else ""
		local function stop(status: "faulted" | "timed_out" | "refused", delivery: Delivery, detail: string): Submission
			return { status = status, delivery = delivery, runId = runId, binding = binding, detail = detail }
		end
		if runId == "" or type(input.code) ~= "string" or input.code == "" then
			return stop("refused", "unsent", "a run needs a non-empty runId and code")
		end
		local banned = refusedCapabilities(input.requires)
		if #banned > 0 then
			return stop(
				"refused",
				"unsent",
				"Open Cloud execution cannot provide: " .. table.concat(banned, ", ") .. "; the cases were not run"
			)
		end
		local script = if binding == "caller" then input.code else ("local runId = %q; %s"):format(runId, input.code)
		if input.binaryInput and not inputPath(u, input.binaryInput) then
			return stop("refused", "unsent", "invalid binary input path for universe")
		elseif #script > 4000000 then
			return stop("refused", "unsent", "script exceeds 4 MB")
		end
		local body = json.serialize {
			script = script,
			binaryInput = input.binaryInput,
			enableBinaryOutput = input.enableBinaryOutput,
			timeout = if input.timeoutSeconds then tostring(input.timeoutSeconds) .. "s" else nil,
		}
		local sent = send(c, callFor(c, "submit", "POST", submitUrl, body), c.reqSec)
		local ex = sent.exchange
		if sent.refused then
			return stop("refused", "unsent", ex.detail or "request refused")
		elseif ex.status == "unsent" then
			return stop("faulted", "unsent", ex.detail or "request was not sent")
		elseif ex.status ~= "answered" then
			return stop(
				if sent.expired then "timed_out" else "faulted",
				"possibly_sent",
				(ex.detail or "no answer") .. "; a task may have been created and the submit is not retried"
			)
		elseif not okHttp(ex) then
			local amb = ex.httpStatus == nil or ex.httpStatus == 408 or ex.httpStatus >= 500
			return stop(
				"faulted",
				if amb then "possibly_sent" else "unsent",
				httpDetail("submit", ex) .. (if amb then "; a task may have been created" else "")
			)
		end
		local created = decoded(ex)
		if not created or type(created.path) ~= "string" or type(created.state) ~= "string" then
			return stop("faulted", "possibly_sent", "submit answered without a task path and state; a task may exist")
		elseif not canonicalTaskPath(created.path, u, p, v) then
			return stop(
				"faulted",
				"answered",
				("the task path %q is outside the requested universe, place and version"):format(
					string.sub(created.path, 1, 256)
				)
			)
		end
		return {
			status = "submitted",
			delivery = "answered",
			runId = runId,
			binding = binding,
			state = created.state,
			task = created,
			handle = {
				path = created.path,
				runId = runId,
				universeId = u,
				placeId = p,
				versionId = v,
				binding = binding,
				enableBinaryOutput = input.enableBinaryOutput,
			},
		}
	end
	local function owned(h: Handle): boolean
		return type(h) == "table"
			and type(h.runId) == "string"
			and h.runId ~= ""
			and h.universeId == u
			and h.placeId == p
			and h.versionId == v
			and canonicalTaskPath(h.path, u, p, v)
	end
	local function watchOwned(h: Handle, collect: boolean): Outcome
		if not owned(h) then
			local id = if type(h) == "table" and type(h.runId) == "string" then h.runId else ""
			return outcomeOf(
				id,
				"refused",
				"unsent",
				nil,
				"handle does not belong to this universe, place, version and run"
			)
		end
		return watch(c, h, "answered", collect)
	end
	return {
		submit = submit,
		run = function(input: RunInput): Outcome
			local began = c.now()
			local sub = submit(input)
			if sub.handle == nil then
				assert(sub.status ~= "submitted")
				return outcomeOf(sub.runId, sub.status, sub.delivery, sub.binding, sub.detail)
			end
			local submitted = c.now()
			local out = watch(c, sub.handle, "answered", true)
			out.timing.submitSeconds, out.timing.totalSeconds = submitted - began, c.now() - began
			return out
		end,
		poll = function(h: Handle)
			return watchOwned(h, false)
		end,
		reconcile = function(h: Handle)
			return watchOwned(h, true)
		end,
		logs = function(h: Handle): LogsOutcome
			if not owned(h) then
				return {
					ok = false,
					text = "",
					delivery = "unsent",
					diagnostics = { "handle is not owned by this session" },
				}
			end
			local diag: { string } = {}
			local text = collectLogs(c, h, diag)
			return { ok = #diag == 0, text = text, delivery = "answered", diagnostics = diag }
		end,
	}
end

return {
	create = createSession,
	outcomeOf = outcomeOf,
	unsupported = unsupported,
	refusedCapabilities = refusedCapabilities,
	TERMINAL = TERMINAL,
	UNSUPPORTED_NAMES = UNSUPPORTED_NAMES,
}
