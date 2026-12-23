--!strict
local Capability = require "./capability"
local Harness = require "./harness"
local Plan = require "./plan"
local ReportModel = require "./report"
local Types = require "./types"
local Shape = require "./shape"

type BatchOutcome = Types.BatchOutcome
type BatchStatus = Types.BatchStatus
type PlanBatch = Types.PlanBatch
type PlanUnit = Types.PlanUnit
type Report = Types.Report

local SCHEMA_VERSION = 1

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
export type Fixture = { name: string, acquire: () -> (), release: (() -> ())? }
export type Options = {
	fixtures: { Fixture }?,
	batchCount: number?,
	parallel: number?,
	selection: Types.PlanSelection?,
	batching: Types.BatchingMode?,
}
export type Account = { ran: { string }, unsupported: { [string]: { string } }, notRun: { string }, complete: boolean }

local FAILING_FACTS: { [string]: boolean } = {
	["unexpected-batch-outcome"] = true,
	["fixture-setup-failed"] = true,
	["fixture-cleanup-failed"] = true,
	["attempt-disagreement"] = true,
	["no-cases"] = true,
}
local VALID_STATUS: { [string]: BatchStatus } =
	{ returned = "returned", faulted = "faulted", timed_out = "timed_out", cancelled = "cancelled" }
local STOP_FACT: { [string]: string } =
	{ cancelled = "cancelled", ["run-deadline"] = "run-deadline-exceeded", ["fail-fast"] = "fail-fast-stopped" }
local ensure = Shape.ensure

local function checkedHost(host: Host): Host
	ensure(type(host) == "table", "execute requires a host adapter", 3)
	ensure(type(host.name) == "string" and host.name ~= "", "a host adapter must name itself", 3)
	ensure(type(host.now) == "function", "a host adapter must supply a monotonic now function", 3)
	ensure(type(host.runBatch) == "function", "a host adapter must supply runBatch", 3)
	ensure(
		type(host.environment) == "table" and type(host.capabilities) == "table",
		"a host adapter must declare an environment and a capability set",
		3
	)
	return host
end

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

local function execute(planDraft: Types.PlanDraft | Types.Plan, host: Host, options: Options?): Types.ExecutionReport
	local checkedPlan = Plan.validate(planDraft)
	local settings: Options = options or {}
	local selected = if settings.selection ~= nil then Plan.select(checkedPlan, settings.selection) else checkedPlan
	local complete, adapter, policy = #selected.units == #checkedPlan.units, checkedHost(host), selected.policy
	local declared, digest = Capability.sorted(adapter.capabilities, "host capabilities"), Plan.digest(selected)
	local facts: { Types.Fact } = {}
	local function fact(code: string, subject: string, detail: string)
		facts[#facts + 1] = {
			code = code,
			subject = subject,
			detail = detail,
			severity = if FAILING_FACTS[code] then "failure" else "limitation",
		}
	end
	local env = table.clone(adapter.environment)
	env["verify.executionSchema"], env["verify.plan"] = tostring(SCHEMA_VERSION), selected.id
	env["verify.planSchema"], env["verify.planDigest"] = tostring(selected.schemaVersion), digest

	local payloads: { Types.ShardPayload } = {}
	local function pushSynthetic(
		pid: string,
		id: string,
		name: string,
		status: "failed" | "skipped" | "unsupported" | "timed_out" | "cancelled",
		source: string?,
		phase: Types.FailurePhase?,
		msg: string?,
		skipReason: string?,
		missing: { string }?
	)
		payloads[#payloads + 1] = {
			id = pid,
			report = Harness.syntheticReport {
				executor = adapter.name,
				environment = env,
				capabilities = declared,
				id = id,
				source = source,
				name = name,
				status = status,
				phase = phase,
				message = msg,
				skipReason = skipReason,
				missingCapabilities = missing,
			},
		}
	end
	local function unitReport(
		u: PlanUnit,
		suffix: string,
		status: "failed" | "skipped" | "unsupported" | "timed_out" | "cancelled",
		phase: Types.FailurePhase?,
		msg: string?,
		skipReason: string?,
		missing: { string }?
	)
		pushSynthetic(
			("payload-%d"):format(#payloads + 1),
			("unit:%s:%s"):format(u.id, suffix),
			u.id,
			status,
			u.locator,
			phase,
			msg,
			skipReason,
			missing
		)
	end

	if not complete then
		fact(
			"focused-run",
			selected.id,
			("%d of %d unit(s) were selected; this run proves nothing about the %d it did not run, and is not the plan"):format(
				#selected.units,
				#checkedPlan.units,
				#checkedPlan.units - #selected.units
			)
		)
	end
	local planNeg = Capability.negotiate(declared, selected.requires)
	if not planNeg.satisfied then
		fact("plan-capability-missing", selected.id, Capability.explain(planNeg))
	end
	local runnable: { PlanUnit }, unsupIds: { string } = {}, {}
	for _, u in selected.units do
		local neg = Capability.negotiate(declared, Capability.union(selected.requires, u.requires))
		if neg.satisfied then
			runnable[#runnable + 1] = u
		else
			unsupIds[#unsupIds + 1] = u.id
			unitReport(u, "unsupported", "unsupported", nil, nil, nil, neg.missing)
		end
	end
	if #unsupIds > 0 then
		fact(
			"capability-missing",
			table.concat(unsupIds, ","),
			("%d unit(s) were not dispatched; the host declared %s"):format(
				#unsupIds,
				if #declared > 0 then table.concat(declared, ", ") else "no capability"
			)
		)
	end

	local reqPar = settings.parallel or policy.maxParallelBatches
	local parallel = math.max(1, math.floor(math.min(reqPar, adapter.maxParallelBatches or reqPar)))
	local groups: { [string]: boolean }, groupCount = {}, 0
	for _, u in runnable do
		local k = if u.group ~= nil then "g:" .. u.group else "u:" .. u.id
		if not groups[k] then
			groups[k] = true
			groupCount += 1
		end
	end
	local batchCount = settings.batchCount or policy.batchCount or math.max(1, math.min(parallel, groupCount))
	local batching: Types.BatchingMode = settings.batching or "count"
	local batches = Plan.partition({
		schemaVersion = selected.schemaVersion,
		id = selected.id,
		requires = selected.requires,
		policy = policy,
		units = runnable,
	}, batchCount, batching)

	if policy.failFast and parallel > 1 then
		fact(
			"fail-fast-granularity",
			selected.id,
			(if adapter.runQueue ~= nil
				then "fail-fast stops new dispatch after a reported failure; up to %d batch(es) already in flight still finish"
				else "fail-fast is evaluated between dispatch chunks of %d batch(es), so batches already in flight when a failure appeared still ran"):format(
				parallel
			)
		)
	end

	local acquired: { Fixture }, fixtureFailure: string? = {}, nil
	for _, fx in settings.fixtures or {} do
		ensure(fx.name ~= "", "a fixture must be named")
		local ok, thrown: unknown = pcall(fx.acquire)
		if not ok then
			fixtureFailure = fx.name
			fact("fixture-setup-failed", fx.name, tostring(thrown))
			break
		end
		acquired[#acquired + 1] = fx
	end

	local attempts: { Types.AttemptRecord }, batchRecords: { Types.BatchRecord } = {}, {}
	local adopted: { [number]: Report }, lastDetail: { [number]: string } = {}, {}
	local lastStatus: { [number]: BatchStatus }, attemptCount: { [number]: number } = {}, {}
	local producedReports: { [number]: { Report } }, dispatched: { [number]: boolean } = {}, {}
	local stopped: string? = if fixtureFailure ~= nil
		then ("fixture %s did not acquire"):format(fixtureFailure)
		else nil
	local stopKind = if fixtureFailure ~= nil then "fixture" else ""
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
		if rep ~= nil then
			local list = producedReports[b.index]
			if list == nil then
				list = {}
				producedReports[b.index] = list
			end
			list[#list + 1] = rep
			if st == "returned" then
				adopted[b.index] = rep
			end
		end
		attempts[#attempts + 1] = {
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
		attemptCount[b.index], lastStatus[b.index] = att, st
		lastDetail[b.index], dispatched[b.index] = det or tostring(st), true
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
				local st, rep = lastStatus[b.index], adopted[b.index]
				if
					st ~= "returned"
					and attempt < policy.retry.maxAttempts
					and table.find(policy.retry.on, st) ~= nil
				then
					retryQueue[#retryQueue + 1] = b.index
				end
				if policy.failFast and rep ~= nil and hasFailure(rep) then
					stopKind, stopped = "fail-fast", ("fail-fast stopped the run after %s"):format(b.id)
				end
			end
		end
		if stopped ~= nil or #retryQueue == 0 or attempt >= policy.retry.maxAttempts then
			break
		end
		queue, attempt = retryQueue, attempt + 1
	end

	for i = #acquired, 1, -1 do
		local fx = acquired[i]
		if fx.release ~= nil then
			local ok, thrown: unknown = pcall(fx.release)
			if not ok then
				fact("fixture-cleanup-failed", fx.name, tostring(thrown))
			end
		end
	end

	for _, b in batches do
		local i, ids: { string } = b.index, {}
		for _, u in b.units do
			ids[#ids + 1] = u.id
		end
		local rec: Types.BatchRecord = {
			id = b.id,
			index = i,
			units = ids,
			dispatched = dispatched[i] == true,
			attempts = attemptCount[i] or 0,
			outcome = lastStatus[i],
			reason = lastDetail[i],
		}
		batchRecords[#batchRecords + 1] = rec
		local prod = producedReports[i]
		if
			prod ~= nil
			and #prod > 1
			and ReportModel.verdictDigest(prod[1]) ~= ReportModel.verdictDigest(prod[#prod])
		then
			fact(
				"attempt-disagreement",
				b.id,
				("%d attempts produced different verdicts for %s: every attempt is retained below"):format(
					#prod,
					table.concat(ReportModel.verdictDifferences(prod[1], prod[#prod]), ", ")
				)
			)
		end
		if (attemptCount[i] or 0) > 1 then
			fact(
				"retry-performed",
				b.id,
				("%d attempts were made under the plan's infrastructure retry policy; no correctness verdict was retried"):format(
					attemptCount[i]
				)
			)
		end
		local rep = adopted[i]
		if rep ~= nil then
			for pos = #attempts, 1, -1 do
				local c = attempts[pos]
				if c.batchIndex == i and c.produced and c.status == "returned" then
					c.adopted = true
					break
				end
			end
			if adapter.artifact ~= nil then
				for _, res in rep.results do
					for ai, art in res.artifacts do
						local ok, repArt = pcall(adapter.artifact, res.id, art)
						if ok and type(repArt) == "table" then
							res.artifacts[ai] = repArt
						elseif not ok then
							fact("artifact-sink-failed", art.name, tostring(repArt))
						end
					end
				end
			end
			payloads[#payloads + 1] = { id = b.id, report = rep }
		elseif #b.units > 0 and rec.dispatched then
			local st, det = lastStatus[i], lastDetail[i]
			fact("batch-not-returned", b.id, ("%s: %s"):format(tostring(st), det))
			local suf = if st == "timed_out" then "timed-out" elseif st == "cancelled" then "cancelled" else "faulted"
			local ust: "failed" | "timed_out" | "cancelled" = if st == "timed_out"
				then "timed_out"
				elseif st == "cancelled" then "cancelled"
				else "failed"
			for _, u in b.units do
				unitReport(u, suf, ust, "executor", det)
			end
		end
	end

	if type(stopped) == "string" then
		if STOP_FACT[stopKind] ~= nil then
			fact(STOP_FACT[stopKind], selected.id, stopped)
		end
		for _, b in batches do
			if dispatched[b.index] == true then
				continue
			end
			for _, u in b.units do
				if stopKind == "run-deadline" then
					unitReport(u, "not-dispatched", "timed_out", "executor", stopped)
				elseif stopKind == "fail-fast" then
					unitReport(u, "not-dispatched", "skipped", nil, nil, stopped)
				else
					unitReport(u, "not-dispatched", "cancelled", "executor", stopped)
				end
			end
		end
	end

	local composed = ReportModel.compose(payloads, adapter.name, env)
	if composed.total == 0 then
		fact("no-cases", selected.id, "the plan dispatched no case at all, so this run proved nothing")
	end
	local payloadCount = #payloads
	for i, entry in facts do
		if entry.severity == "failure" then
			pushSynthetic(
				("fact-%d"):format(i),
				("execution:%s:%s"):format(entry.code, entry.subject),
				entry.code,
				"failed",
				nil,
				"executor",
				entry.detail
			)
		end
	end
	return {
		schemaVersion = SCHEMA_VERSION,
		provenance = {
			planId = selected.id,
			planSchemaVersion = selected.schemaVersion,
			planDigest = digest,
			unitCount = #selected.units,
			planUnitCount = #checkedPlan.units,
			complete = complete,
			host = adapter.name,
			batchCount = batchCount,
			parallelism = parallel,
			batching = batching,
		},
		capabilities = declared,
		batches = batchRecords,
		attempts = attempts,
		facts = facts,
		report = if #payloads > payloadCount then ReportModel.compose(payloads, adapter.name, env) else composed,
	}
end

local function account(plan: Types.Plan, execution: Types.ExecutionReport): Account
	local returned: { [string]: boolean } = {}
	for _, b in execution.batches do
		if b.dispatched and b.outcome == "returned" then
			for _, id in b.units do
				returned[id] = true
			end
		end
	end
	local res: Account = { ran = {}, unsupported = {}, notRun = {}, complete = true }
	for _, u in plan.units do
		local neg = Capability.negotiate(execution.capabilities, u.requires)
		if #neg.missing > 0 then
			res.unsupported[u.id] = neg.missing
			res.complete = false
		elseif returned[u.id] then
			res.ran[#res.ran + 1] = u.id
		else
			res.notRun[#res.notRun + 1] = u.id
			res.complete = false
		end
	end
	return res
end

return { SCHEMA_VERSION = SCHEMA_VERSION, execute = execute, account = account }
