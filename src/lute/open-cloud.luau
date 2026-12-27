--!strict

local json = require "@std/json"
local net = require "@std/net"
local task = require "@std/task"
local Core = require "../core"
local Channel = require "../roblox/report-channel"
local digest = require "./hash"
local Permission = require "./authorization"
local Wire = require "./wire"
local budget = require "./cloud-budget"

export type Purpose = "submit" | "poll" | "logs" | "input" | "upload" | "download"
type Method = "GET" | "POST" | "PUT"
type OutcomeStatus = "returned" | "faulted" | "timed_out" | "refused"
export type Authorization = Permission.Authorization
export type Place = { placeId: string, versionId: string }
export type Binding = "run" | "caller"
export type Delivery = "unsent" | "possibly_sent" | "answered"
export type Timing = { submitSeconds: number?, pollSeconds: number, totalSeconds: number, polls: number }
export type Exchange = {
	status: "answered" | "unsent" | "unanswered",
	httpStatus: number?,
	body: string?,
	detail: string?,
}
export type Call = Place & {
	purpose: Purpose,
	method: Method,
	url: string,
	body: string?,
	digest: string,
	universeId: string,
	taskPath: string?,
}
export type Transport = (call: Call, deadline: number) -> Exchange
export type Connection = {
	universeId: string,
	request: Transport,
	authorize: (Call) -> Authorization,
	requestSeconds: number?,
	pollSeconds: number?,
	pollIntervalSeconds: number?,
	logPages: number?,
	logBytes: number?,
	now: (() -> number)?,
	sleep: ((seconds: number) -> ())?,
}
export type Options = Connection & Place
export type Handle = Place & {
	path: string,
	runId: string,
	universeId: string,
	binding: Binding?,
	enableBinaryOutput: boolean?,
}
type BaseResult = { delivery: Delivery, runId: string, state: string?, handle: Handle?, detail: string? }
type ExecResult = BaseResult & {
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
export type BatchResult = { outcome: Outcome, attempts: { Outcome } }
export type RunInput = TaskInput & { requires: { string }?, binding: Binding?, timeoutSeconds: number? }
export type BundleInput = {
	onBatch: ((number, BatchResult) -> ())?,
	bundle: string,
	entry: string,
	timeoutSeconds: number?,
	batches: { { runId: string, payload: unknown, requires: { string }? } },
}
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
export type HostOptions = {
	connection: Options,
	codeForBatch: (Core.PlanBatch) -> string,
	runId: ((Core.PlanBatch) -> string)?,
	capabilities: { string }?,
	onOutcome: ((batch: Core.PlanBatch, outcome: Outcome) -> ())?,
}
export type Fetch = (url: string, metadata: net.Metadata) -> net.Response
export type TransportOptions = { headers: (call: Call) -> { [string]: string }, fetch: Fetch? }
export type TaskOutcome = ExecResult & { results: { unknown }, values: { unknown } }
type Config = Place & {
	conn: Connection,
	reserve: ((purpose: Purpose, deadline: number?) -> boolean)?,
	reqSec: number,
	pollSec: number,
	intSec: number,
	logPages: number,
	logBytes: number,
	now: () -> number,
	sleep: (number) -> (),
}
type Sent = { exchange: Exchange, refused: boolean, expired: boolean }

local API = "https://apis.roblox.com/cloud/v2/"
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
local UNSUPPORTED_SET: { [string]: boolean } = {}
for _, name in UNSUPPORTED_NAMES do
	UNSUPPORTED_SET[name] = true
end
local UUID_PAT = "^"
	.. ("%x"):rep(8)
	.. "%-"
	.. ("%x"):rep(4)
	.. "%-"
	.. ("%x"):rep(4)
	.. "%-"
	.. ("%x"):rep(4)
	.. "%-"
	.. ("%x"):rep(12)
	.. "$"
local BUNDLE_SCRIPT = [[
local roots = game:GetService("SerializationService"):DeserializeInstancesAsync(({...})[1].BinaryInput)
assert(#roots == 1, "expected one bundle root")
local root, name = roots[1], %q
root.Parent = game:GetService("ServerScriptService")
local entry = if root.Name == name and root:IsA("ModuleScript") then root else root:FindFirstChild(name)
assert(entry and entry:IsA("ModuleScript"), "missing bundle entry " .. name)
local http = game:GetService("HttpService")
return http:JSONEncode({ runId = runId, report = require(entry)(http:JSONDecode(%q), runId, root) })
]]

local function unsupported(cap: string): boolean
	return UNSUPPORTED_SET[cap] == true or string.sub(cap, 1, 13) == "action:input."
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
local function finiteSec(v: number?, fallback: number): number
	local s = if v == nil then fallback else v
	if not (s > 0 and s < math.huge) then
		error("Open Cloud durations must be finite and positive", 3)
	end
	return s
end
local function digits(v: unknown): boolean
	return type(v) == "string" and string.match(v, "^[1-9][0-9]*$") ~= nil
end
local function failSent(status: "unsent" | "unanswered", detail: string, refused: boolean, expired: boolean): Sent
	return { exchange = { status = status, detail = detail }, refused = refused, expired = expired }
end
local function sendOnce(c: Config, call: Call, seconds: number): Sent
	local asked, verdict = pcall(c.conn.authorize, call)
	if not asked then
		return failSent("unsent", "authorize raised: " .. tostring(verdict), true, false)
	elseif type(verdict) ~= "table" or verdict.ok ~= true then
		local r = if type(verdict) == "table" and verdict.reason ~= nil then verdict.reason else "request refused"
		return failSent("unsent", r, true, false)
	end
	local limit, slot: { done: boolean, ex: Exchange? } = c.now() + seconds, { done = false, ex = nil }
	task.spawn(function()
		local ok, v = pcall(c.conn.request, call, limit)
		slot.ex = if ok then v else { status = "unanswered", detail = "transport raised: " .. tostring(v) }
		slot.done = true
	end)
	while not slot.done and c.now() < limit do
		c.sleep(0.005)
	end
	if not slot.done or slot.ex == nil then
		return failSent("unanswered", call.purpose .. " exceeded its request deadline", false, true)
	elseif type(slot.ex) ~= "table" then
		return failSent("unanswered", "transport returned a malformed exchange", false, false)
	end
	return { exchange = slot.ex, refused = false, expired = c.now() >= limit }
end
local function retryableStatus(purpose: Purpose, code: number?): boolean
	if code == 429 or code == 503 then
		return true
	end
	if purpose == "poll" or purpose == "logs" or purpose == "download" then
		return code == 408 or code == 500 or code == 502 or code == 504
	end
	return false
end
local function send(c: Config, call: Call, seconds: number, deadline: number?): Sent
	local reserve = c.reserve
	if not reserve then
		return sendOnce(c, call, seconds)
	end
	local delay = 1
	while true do
		if not reserve(call.purpose, deadline) then
			return failSent("unsent", "request budget expired", false, true)
		end
		local sent = sendOnce(c, call, if deadline then math.min(seconds, deadline - c.now()) else seconds)
		local ex = sent.exchange
		if ex.status ~= "answered" or not retryableStatus(call.purpose, ex.httpStatus) or delay > 16 then
			return sent
		end
		c.sleep(if deadline then math.clamp(deadline - c.now(), 0, delay) else delay)
		delay *= 2
	end
end
local function callFor(c: Config, purpose: Purpose, method: Method, url: string, body: string?, taskPath: string?): Call
	return {
		purpose = purpose,
		method = method,
		url = url,
		body = body,
		taskPath = taskPath,
		digest = digest(method .. " " .. url .. "\n" .. (body or "")),
		universeId = c.conn.universeId,
		placeId = c.placeId,
		versionId = c.versionId,
	}
end
local function okHttp(ex: Exchange): boolean
	return ex.status == "answered" and type(ex.httpStatus) == "number" and ex.httpStatus >= 200 and ex.httpStatus < 300
end
local function httpDetail(label: string, ex: Exchange): string
	return ("%s: HTTP %s %s"):format(label, tostring(ex.httpStatus), string.sub(ex.body or "", 1, 300))
end
local function decoded(ex: Exchange): { [string]: unknown }?
	local ok, v = pcall(Wire.parse, ex.body or "")
	return if ok and type(v) == "table" then Wire.record(v) else nil
end
local function inputPath(u: string, p: string): boolean
	return string.match(p, "^universes/" .. u .. "/luau%-execution%-session%-task%-binary%-inputs/[%w_%-]+$") ~= nil
end
local function transfer(c: Config, uri: unknown, bytes: string?): (string?, string?)
	if type(uri) ~= "string" or not uri:match "^https://[^/%s]+/" then
		return nil, "missing or invalid HTTPS binary transfer URI"
	end
	local call = callFor(c, if bytes then "upload" else "download", if bytes then "PUT" else "GET", uri, bytes)
	local ex = send(c, call, c.reqSec).exchange
	if not okHttp(ex) then
		return nil, ("binary %s failed (%s, HTTP %s)"):format(call.purpose, ex.status, tostring(ex.httpStatus))
	elseif bytes == nil and (ex.body == nil or #ex.body > 256 * 1024 * 1024) then
		return nil, "missing or oversized binary output"
	end
	return ex.body or "", nil
end
local function upload(c: Config, bytes: string): string
	assert(#bytes > 0 and #bytes <= 100 * 1024 * 1024, "binary input must contain 1 byte to 100 MiB")
	local u = c.conn.universeId
	local url = API .. "universes/" .. u .. "/luau-execution-session-task-binary-inputs"
	local ex = send(c, callFor(c, "input", "POST", url, json.serialize { size = #bytes }), c.reqSec).exchange
	assert(okHttp(ex), ex.detail or httpDetail("binary input", ex))
	local input = assert(decoded(ex), "invalid binary input response")
	local path = input.path
	assert(type(path) == "string" and inputPath(u, path), "invalid binary input path for universe")
	local sent, err = transfer(c, input.uploadUri, bytes)
	assert(sent, err)
	return path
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
local function configurePlace(conn: Connection, placeId: string, versionId: string): Config
	if type(conn) ~= "table" or type(conn.request) ~= "function" or type(conn.authorize) ~= "function" then
		error("Open Cloud requires caller-supplied request and authorize functions", 3)
	elseif not (digits(conn.universeId) and digits(placeId) and digits(versionId)) then
		error("Open Cloud requires exact positive-integer universeId, placeId and versionId strings", 3)
	end
	return {
		conn = conn,
		placeId = placeId,
		versionId = versionId,
		reqSec = finiteSec(conn.requestSeconds, 30),
		pollSec = finiteSec(conn.pollSeconds, 330),
		intSec = finiteSec(conn.pollIntervalSeconds, 2),
		logPages = math.floor(finiteSec(conn.logPages, 20)),
		logBytes = math.floor(finiteSec(conn.logBytes, 65536)),
		now = conn.now or os.clock,
		sleep = conn.sleep or function(s: number)
			task.wait(s)
		end,
	}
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
local function connect(o: Options): Session
	return createSession(configurePlace(o, o.placeId, o.versionId))
end
local function bundleHost(conn: Connection, places: { Place }): (BundleInput) -> { BatchResult }
	assert(#places > 0, "a bundle host needs a place")
	local configs: { Config }, seen: { [string]: boolean } = {}, {}
	for i, pl in places do
		assert(not seen[pl.placeId], "duplicate bundle host place")
		seen[pl.placeId] = true
		configs[i] = configurePlace(conn, pl.placeId, pl.versionId)
	end
	local first = configs[1]
	local reserve = budget(first.now, first.sleep)
	first.reserve = reserve
	local occupied, cursor, active = table.create(#configs, 0), 0, 0
	local function acquire(): number
		while true do
			for _ = 1, #configs do
				cursor = cursor % #configs + 1
				if occupied[cursor] < 10 then
					occupied[cursor] += 1
					active += 1
					return cursor
				end
			end
			assert(active > 0, "all place slots have unresolved submissions")
			task.wait(0.05)
		end
	end
	return function(input: BundleInput): { BatchResult }
		assert(input.entry ~= "" and #input.batches > 0, "expected a bundle entry and batches")
		local timeoutSeconds = finiteSec(input.timeoutSeconds, 240)
		assert(timeoutSeconds <= 300, "Open Cloud task timeout cannot exceed 300 seconds")
		local ids: { [string]: boolean }, scripts: { string } = {}, table.create<<string>>(#input.batches)
		for i, b in input.batches do
			assert(b.runId ~= "" and not ids[b.runId], "expected unique, nonempty batch run IDs")
			ids[b.runId] = true
			local banned = refusedCapabilities(b.requires)
			assert(#banned == 0, "unsupported bundle requirements: " .. table.concat(banned, ", "))
			scripts[i] = BUNDLE_SCRIPT:format(input.entry, Wire.encode(b.payload))
		end
		local started, path = first.now(), upload(first, input.bundle)
		local left = #input.batches
		local results: { BatchResult }, problem: string? = {}, nil
		for i = 1, left do
			task.spawn(function()
				local ok, res = pcall(function(): BatchResult
					local b, attempts: { Outcome } = input.batches[i], {}
					while true do
						local slot = acquire()
						local cfg = table.clone(configs[slot])
						cfg.reserve = function(purpose, deadline)
							return reserve(purpose, if purpose == "submit" then started + 900 else deadline)
						end
						local req: RunInput = {
							code = scripts[i],
							runId = b.runId,
							binaryInput = path,
							timeoutSeconds = timeoutSeconds,
						}
						local ran, out = pcall(createSession(cfg).run, req)
						active -= 1
						if not ran then
							error(tostring(out), 0)
						end
						if out.delivery == "unsent" or (out.state and TERMINAL[out.state]) then
							occupied[slot] -= 1
						end
						attempts[#attempts + 1] = out
						local err = if out.task then out.task.error else nil
						local retry = out.state == "FAILED"
							and type(err) == "table"
							and Wire.record(err).code == "INTERNAL_ERROR"
						if not retry or #attempts == 3 then
							local batchRes = { outcome = out, attempts = attempts }
							if input.onBatch then
								input.onBatch(i, batchRes)
							end
							return batchRes
						end
						first.sleep(2 ^ (#attempts - 1))
					end
				end)
				if ok then
					results[i] = res
				else
					problem = tostring(res)
				end
				left -= 1
			end)
		end
		while left > 0 do
			task.wait(0.01)
		end
		if problem then
			error(problem, 2)
		end
		return results
	end
end
local function describe(o: Outcome): string
	local parts: { string } = { o.detail or o.status, "delivery " .. o.delivery }
	if o.state ~= nil then
		parts[#parts + 1] = "task state " .. o.state
	end
	if o.handle ~= nil then
		parts[#parts + 1] = "task " .. o.handle.path
	end
	return "open-cloud: " .. table.concat(parts, "; ")
end
local function host(o: HostOptions): Core.Host
	local session, declared: { string }, counter, prior: { [string]: Outcome } = connect(o.connection), {}, 0, {}
	for _, cap in o.capabilities or { "open-cloud-server" } do
		if unsupported(cap) then
			error("Open Cloud host cannot declare capability " .. cap, 2)
		end
		declared[#declared + 1] = cap
	end
	local now = o.connection.now or os.clock
	return {
		name = "roblox-open-cloud",
		capabilities = declared,
		now = now,
		environment = {
			runtime = "roblox-open-cloud",
			universeId = o.connection.universeId,
			placeId = o.connection.placeId,
			versionId = o.connection.versionId,
		},
		runBatch = function(batch: Core.PlanBatch): Core.BatchOutcome
			local required: { string } = {}
			for _, unit in batch.units do
				for _, req in unit.requires do
					required[#required + 1] = req
				end
			end
			local prev = prior[batch.id]
			local out: Outcome
			if prev and prev.handle and prev.status == "timed_out" then
				out = session.reconcile(prev.handle)
			elseif prev and prev.delivery == "possibly_sent" then
				out = outcomeOf(
					prev.runId,
					"faulted",
					"possibly_sent",
					nil,
					"an earlier submit for this batch has an unknown outcome and is not resubmitted"
				)
			else
				counter += 1
				local runId = if o.runId
					then o.runId(batch)
					else ("%s:%d:%d"):format(batch.id, math.floor(now() * 1000), counter)
				out = session.run { code = o.codeForBatch(batch), runId = runId, requires = required }
			end
			prior[batch.id] = out
			if o.onOutcome then
				pcall(o.onOutcome, batch, out)
			end
			if out.status == "returned" and out.report then
				return { status = "returned", report = out.report }
			end
			return { status = if out.status == "timed_out" then "timed_out" else "faulted", detail = describe(out) }
		end,
	}
end
local function transport(o: TransportOptions): Transport
	if type(o) ~= "table" or type(o.headers) ~= "function" then
		error("Open Cloud transport requires a caller-supplied headers function", 2)
	end
	local fetch: Fetch = o.fetch or net.request
	return function(call: Call, _deadline: number): Exchange
		local binary = call.purpose == "upload" or call.purpose == "download"
		local asked, supplied: { [string]: string } = true, {}
		if not binary then
			asked, supplied = pcall(o.headers, call)
		end
		if not asked then
			return { status = "unsent", detail = "headers raised: " .. tostring(supplied) }
		elseif type(supplied) ~= "table" then
			return { status = "unsent", detail = "headers returned no header table" }
		end
		local mime = if binary then "application/octet-stream" else "application/json"
		local headers: { [string]: string } = { Accept = mime }
		if call.body ~= nil then
			headers["Content-Type"] = mime
		end
		for k, v in supplied do
			headers[k] = v
		end
		local meta: net.Metadata = { method = call.method, headers = headers, body = call.body }
		local sent, res = pcall(fetch, call.url, meta)
		if not sent then
			return { status = "unanswered", detail = "the request raised before an answer" }
		elseif type(res) ~= "table" or type(res.status) ~= "number" then
			return { status = "unanswered", detail = "the request returned no HTTP status" }
		end
		return { status = "answered", httpStatus = res.status, body = res.body }
	end
end
local function taskOutcome(o: Outcome): TaskOutcome
	local results: { unknown } = o.results or {}
	local values: { unknown } = table.create(#results)
	for i, r in results do
		if type(r) == "string" then
			local ok, v = pcall(Wire.parse, r)
			values[i] = if ok then v else r
		else
			values[i] = r
		end
	end
	return {
		status = o.status,
		delivery = o.delivery,
		runId = o.runId,
		state = o.state,
		handle = o.handle,
		results = results,
		values = values,
		binaryOutput = o.binaryOutput,
		detail = o.detail,
		logs = o.logs,
		diagnostics = o.diagnostics,
		timing = o.timing,
	}
end
local function runTask(o: Options, input: TaskInput): TaskOutcome
	local isTbl = type(input) == "table"
	return taskOutcome(connect(o).run {
		code = if isTbl then input.code else "",
		runId = if isTbl then input.runId else "",
		binding = "caller",
		binaryInput = input.binaryInput,
		enableBinaryOutput = input.enableBinaryOutput,
	})
end
local function reconcileTask(o: Options, handle: Handle): TaskOutcome
	local owned: Handle = if type(handle) == "table" then table.clone(handle) else handle
	if type(owned) == "table" then
		owned.binding = "caller"
	end
	return taskOutcome(connect(o).reconcile(owned))
end

return {
	bundleHost = bundleHost,
	uploadInput = function(o: Options, bytes: string): string
		return upload(configurePlace(o, o.placeId, o.versionId), bytes)
	end,
	connect = connect,
	host = host,
	transport = transport,
	runTask = runTask,
	reconcileTask = reconcileTask,
	describe = describe,
	refusedCapabilities = refusedCapabilities,
	UNSUPPORTED = UNSUPPORTED_NAMES,
}
