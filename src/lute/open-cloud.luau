--!strict

local net = require "@std/net"
local task = require "@std/task"
local Core = require "../core"
local budget = require "./cloud-budget"
local Request = require "./cloud-request"
local Session = require "./cloud-session"
local Wire = require "./wire"

export type Purpose = Request.Purpose
export type Authorization = Request.Authorization
export type Place = Request.Place
export type Exchange = Request.Exchange
export type Call = Request.Call
export type Transport = Request.Transport
export type Connection = Request.Connection
export type Binding = Session.Binding
export type Delivery = Session.Delivery
export type Timing = Session.Timing
export type Handle = Session.Handle
export type Outcome = Session.Outcome
export type TaskInput = Session.TaskInput
export type RunInput = Session.RunInput
export type Submission = Session.Submission
export type LogsOutcome = Session.LogsOutcome
export type Session = Session.Session
export type Options = Connection & Place
export type BatchResult = { outcome: Outcome, attempts: { Outcome } }
export type BundleInput = {
	onBatch: ((number, BatchResult) -> ())?,
	bundle: string,
	entry: string,
	timeoutSeconds: number?,
	batches: { { runId: string, payload: unknown, requires: { string }? } },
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
export type TaskOutcome = Session.ExecResult & { results: { unknown }, values: { unknown } }

local TERMINAL, outcomeOf = Session.TERMINAL, Session.outcomeOf
local unsupported, refusedCapabilities = Session.unsupported, Session.refusedCapabilities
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

local function connect(o: Options): Session
	return Session.create(Request.configure(o, o.placeId, o.versionId))
end
local function bundleHost(conn: Connection, places: { Place }): (BundleInput) -> { BatchResult }
	assert(#places > 0, "a bundle host needs a place")
	local configs: { Request.Config }, seen: { [string]: boolean } = {}, {}
	for i, pl in places do
		assert(not seen[pl.placeId], "duplicate bundle host place")
		seen[pl.placeId] = true
		configs[i] = Request.configure(conn, pl.placeId, pl.versionId)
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
		local timeoutSeconds = Request.finiteSec(input.timeoutSeconds, 240)
		assert(timeoutSeconds <= 300, "Open Cloud task timeout cannot exceed 300 seconds")
		local ids: { [string]: boolean }, scripts: { string } = {}, table.create<<string>>(#input.batches)
		for i, b in input.batches do
			assert(b.runId ~= "" and not ids[b.runId], "expected unique, nonempty batch run IDs")
			ids[b.runId] = true
			local banned = refusedCapabilities(b.requires)
			assert(#banned == 0, "unsupported bundle requirements: " .. table.concat(banned, ", "))
			scripts[i] = BUNDLE_SCRIPT:format(input.entry, Wire.encode(b.payload))
		end
		local started, path = first.now(), Request.upload(first, input.bundle)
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
						local ran, out = pcall(Session.create(cfg).run, req)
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
		return Request.upload(Request.configure(o, o.placeId, o.versionId), bytes)
	end,
	connect = connect,
	host = host,
	transport = transport,
	runTask = runTask,
	reconcileTask = reconcileTask,
	describe = describe,
	refusedCapabilities = refusedCapabilities,
	UNSUPPORTED = Session.UNSUPPORTED_NAMES,
}
