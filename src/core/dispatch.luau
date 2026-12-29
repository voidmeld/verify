--!strict
local ReportModel = require "./report"
local Shape = require "./shape"
local Types = require "./types"

type BatchOutcome = Types.BatchOutcome
type BatchStatus = Types.BatchStatus
type PlanBatch = Types.PlanBatch
type Report = Types.Report

export type Host = {
	name: string,
	capabilities: { string },
	environment: { [string]: string },
	now: () -> number,
	maxParallelBatches: number?,
	runBatch: (batch: PlanBatch) -> BatchOutcome,
	runBatches: ((batches: { PlanBatch }, deliver: (index: number, outcome: BatchOutcome) -> ()) -> ())?,
	runQueue: ((parallel: number, take: () -> PlanBatch?, deliver: (index: number, outcome: BatchOutcome) -> ()) -> ())?,
	artifact: ((unitId: string, artifact: Types.Artifact) -> Types.Artifact)?,
	cancelled: (() -> boolean)?,
}
export type State = {
	status: BatchStatus,
	detail: string,
	attempts: number,
	reports: { Report },
	adopted: Report?,
	record: Types.AttemptRecord?,
}
export type Run = {
	attempts: { Types.AttemptRecord },
	states: { [number]: State },
	stopped: string?,
	stopKind: string,
}
type Request = {
	host: Host,
	policy: Types.PlanPolicy,
	batches: { PlanBatch },
	parallel: number,
	fact: (code: string, subject: string, detail: string) -> (),
	stopped: string?,
}

local VALID_STATUS: { [string]: BatchStatus } =
	{ returned = "returned", faulted = "faulted", timed_out = "timed_out", cancelled = "cancelled" }

local function normalize(outcome: unknown): BatchOutcome
	if type(outcome) ~= "table" then
		return { status = "faulted", detail = "the host returned no batch outcome" }
	end
	local c = Shape.plainRecord(outcome)
	if c == nil then
		return { status = "faulted", detail = "the host must return a plain batch outcome" }
	end
	local st = if type(c.status) == "string" then VALID_STATUS[c.status] else nil
	if st == nil then
		return { status = "faulted", detail = "the host returned an unknown batch status" }
	elseif c.detail ~= nil and type(c.detail) ~= "string" then
		return { status = "faulted", detail = "the host returned an invalid batch detail" }
	end
	return { status = st, detail = c.detail, report = c.report }
end

local function hasFailure(r: Report): boolean
	return r.failed + r.timedOut + r.cancelled > 0
end

local function run(request: Request): Run
	local adapter, policy, batches = request.host, request.policy, request.batches
	local parallel, fact, stopped = request.parallel, request.fact, request.stopped
	local stopKind = if stopped ~= nil then "fixture" else ""
	local attempts: { Types.AttemptRecord }, states: { [number]: State } = {}, {}
	local runStarted = adapter.now()
	local function recordAttempt(b: PlanBatch, att: number, raw: unknown, elapsed: number, pre: Report?): BatchStatus
		local out = normalize(raw)
		local st: BatchStatus, det: string?, rep: Report? = out.status, out.detail, pre
		if rep == nil then
			if out.report ~= nil then
				local ok, val = pcall(ReportModel.decode, out.report)
				if ok then
					rep = val
				elseif st == "returned" then
					st, det = "faulted", "undecodable batch report: " .. tostring(val)
				end
			elseif st == "returned" then
				st, det = "faulted", "the host reported a returned batch with no report"
			end
		end
		local record: Types.AttemptRecord = {
			batchId = b.id,
			batchIndex = b.index,
			attempt = att,
			status = st,
			detail = det,
			produced = rep ~= nil,
			verdictDigest = if rep ~= nil then ReportModel.verdictDigest(rep) else nil,
			durationMicros = Shape.micros(elapsed),
			adopted = false,
		}
		attempts[#attempts + 1] = record
		local state: State = states[b.index] or { status = st, detail = "", attempts = 0, reports = {} }
		states[b.index] = state
		state.status, state.detail, state.attempts = st, det or tostring(st), att
		if rep ~= nil then
			state.reports[#state.reports + 1] = rep
			if st == "returned" then
				state.adopted, state.record = rep, record
			end
		end
		return st
	end

	local function reportDups(dups: { string })
		if #dups > 0 then
			fact(
				"duplicate-batch-outcome",
				table.concat(dups, ","),
				"the host delivered more than one outcome for a batch; the last one was kept"
			)
		end
	end
	local function recordMissing(b: PlanBatch, att: number, ok: boolean, thrown: unknown, kind: string, elapsed: number)
		local reason = if ok
			then "the host delivered no outcome for this batch"
			else ("the host raised during %s dispatch: %s"):format(kind, tostring(thrown))
		fact("missing-batch-outcome", b.id, reason)
		recordAttempt(b, att, { status = "faulted", detail = reason }, elapsed, nil)
	end
	local function shouldStop(): string?
		if adapter.cancelled ~= nil then
			local ok, ans = pcall(adapter.cancelled)
			if ok and ans == true then
				stopKind = "cancelled"
				return "the host cancelled the run"
			end
		end
		local limit = policy.runDeadlineSeconds
		if limit ~= nil and adapter.now() - runStarted >= limit then
			stopKind = "run-deadline"
			return ("the run deadline of %s second(s) elapsed"):format(tostring(limit))
		end
		return nil
	end

	local function runChunk(chunk: { PlanBatch }, att: number)
		local runBatches = adapter.runBatches
		if #chunk == 1 or runBatches == nil then
			for _, b in chunk do
				local t0 = adapter.now()
				local ok, val = pcall(adapter.runBatch, b)
				local out: unknown = if ok
					then val
					else { status = "faulted", detail = "the host raised while running a batch: " .. tostring(val) }
				recordAttempt(b, att, out, adapter.now() - t0, nil)
			end
			return
		end
		local col: { [number]: unknown }, dups: { string }, t0 = {}, {}, adapter.now()
		local ok, thrown: unknown = pcall(runBatches, chunk, function(i: number, out: unknown)
			if col[i] ~= nil then
				dups[#dups + 1] = tostring(i)
			end
			col[i] = out
		end)
		local elapsed = adapter.now() - t0
		reportDups(dups)
		for _, b in chunk do
			if col[b.index] == nil then
				recordMissing(b, att, ok, thrown, "parallel", elapsed)
			else
				recordAttempt(b, att, col[b.index], elapsed, nil)
			end
		end
	end

	local function runQueued(chunk: { PlanBatch }, att: number)
		local dispatch, cursor = assert(adapter.runQueue), 1
		local started: { [number]: number }, dups: { string } = {}, {}
		local outcomes: { [number]: { outcome: BatchOutcome, elapsed: number, decoded: Report? } } = {}
		local function take(): PlanBatch?
			if stopped ~= nil or cursor > #chunk then
				return nil
			end
			stopped = shouldStop()
			if type(stopped) == "string" then
				return nil
			end
			local src = chunk[cursor]
			cursor += 1
			started[src.index] = adapter.now()
			local dl = policy.runDeadlineSeconds
			if dl == nil then
				return src
			end
			local b = table.clone(src)
			local rem = math.max(0, dl - (adapter.now() - runStarted))
			b.deadlineSeconds = math.min(b.deadlineSeconds or rem, rem)
			return b
		end
		local function deliver(i: number, out: BatchOutcome)
			local began = started[i]
			if began == nil then
				fact(
					"unexpected-batch-outcome",
					tostring(i),
					"the host returned a batch it did not take from the queue"
				)
				return
			end
			if outcomes[i] ~= nil then
				dups[#dups + 1] = tostring(i)
			end
			local dec: Report? = nil
			if policy.failFast and stopped == nil and out.status == "returned" and out.report ~= nil then
				local ok, rep = pcall(ReportModel.decode, out.report)
				if ok then
					dec = rep
					if hasFailure(rep) then
						stopKind, stopped = "fail-fast", ("fail-fast stopped the run after batch-%d"):format(i)
					end
				end
			end
			outcomes[i] = { outcome = out, elapsed = adapter.now() - began, decoded = dec }
		end
		local ok, thrown = pcall(function(): boolean
			dispatch(math.min(parallel, #chunk), take, deliver)
			return true
		end)
		reportDups(dups)
		for _, b in chunk do
			local res, began = outcomes[b.index], started[b.index]
			if res ~= nil then
				recordAttempt(b, att, res.outcome, res.elapsed, res.decoded)
			elseif began ~= nil or stopped == nil then
				recordMissing(b, att, ok, thrown, "queued", if began then adapter.now() - began else 0)
			end
		end
	end

	local queue: { number } = {}
	for _, b in batches do
		if #b.units > 0 then
			queue[#queue + 1] = b.index
		end
	end
	local attempt = 1
	while #queue > 0 and stopped == nil do
		local retryQueue: { number }, cursor = {}, 1
		while cursor <= #queue and stopped == nil do
			stopped = shouldStop()
			if type(stopped) == "string" then
				break
			end
			local chunk: { PlanBatch }, queued = {}, adapter.runQueue ~= nil and parallel > 1
			while cursor <= #queue and (queued or #chunk < parallel) do
				chunk[#chunk + 1] = batches[queue[cursor]]
				cursor += 1
			end
			if queued then
				runQueued(chunk, attempt)
			else
				runChunk(chunk, attempt)
			end
			for _, b in chunk do
				local state = states[b.index]
				if
					state ~= nil
					and state.status ~= "returned"
					and attempt < policy.retry.maxAttempts
					and table.find(policy.retry.on, state.status) ~= nil
				then
					retryQueue[#retryQueue + 1] = b.index
				end
				if policy.failFast and state ~= nil and state.adopted ~= nil and hasFailure(state.adopted) then
					stopKind, stopped = "fail-fast", ("fail-fast stopped the run after %s"):format(b.id)
				end
			end
		end
		if stopped ~= nil or #retryQueue == 0 or attempt >= policy.retry.maxAttempts then
			break
		end
		queue, attempt = retryQueue, attempt + 1
	end

	return { attempts = attempts, states = states, stopped = stopped, stopKind = stopKind }
end

return { run = run }
