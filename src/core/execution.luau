--!strict
local Capability = require "./capability"
local Dispatch = require "./dispatch"
local Harness = require "./harness"
local Plan = require "./plan"
local ReportModel = require "./report"
local Types = require "./types"
local Shape = require "./shape"

type PlanUnit = Types.PlanUnit

local SCHEMA_VERSION = 1

export type Host = Dispatch.Host
export type Fixture = { name: string, acquire: () -> (), release: (() -> ())? }
export type Options = {
	fixtures: { Fixture }?,
	batchCount: number?,
	parallel: number?,
	selection: Types.PlanSelection?,
	batching: Types.BatchingMode?,
}
type SyntheticStatus = "failed" | "skipped" | "unsupported" | "timed_out" | "cancelled"
type Why = { source: string?, message: string?, skipReason: string?, missing: { string }? }
export type Account = { ran: { string }, unsupported: { [string]: { string } }, notRun: { string }, complete: boolean }

local FAILING_FACTS: { [string]: boolean } = {
	["unexpected-batch-outcome"] = true,
	["fixture-setup-failed"] = true,
	["fixture-cleanup-failed"] = true,
	["attempt-disagreement"] = true,
	["no-cases"] = true,
}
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
	local function synthesize(payload: string, id: string, name: string, status: SyntheticStatus, why: Why)
		payloads[#payloads + 1] = {
			id = payload,
			report = Harness.syntheticReport {
				executor = adapter.name,
				environment = env,
				capabilities = declared,
				id = id,
				source = why.source,
				name = name,
				status = status,
				phase = if why.message ~= nil then "executor" else nil,
				message = why.message,
				skipReason = why.skipReason,
				missingCapabilities = why.missing,
			},
		}
	end
	local function unitReport(u: PlanUnit, suffix: string, status: SyntheticStatus, why: Why)
		why.source = u.locator
		synthesize(("payload-%d"):format(#payloads + 1), ("unit:%s:%s"):format(u.id, suffix), u.id, status, why)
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
			unitReport(u, "unsupported", "unsupported", { missing = neg.missing })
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

	local run = Dispatch.run {
		host = adapter,
		policy = policy,
		batches = batches,
		parallel = parallel,
		fact = fact,
		stopped = if fixtureFailure ~= nil then ("fixture %s did not acquire"):format(fixtureFailure) else nil,
	}
	local attempts, stopped, stopKind = run.attempts, run.stopped, run.stopKind
	local batchRecords: { Types.BatchRecord } = {}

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
		local state, ids: { string } = run.states[b.index], {}
		for _, u in b.units do
			ids[#ids + 1] = u.id
		end
		batchRecords[#batchRecords + 1] = {
			id = b.id,
			index = b.index,
			units = ids,
			dispatched = state ~= nil,
			attempts = if state ~= nil then state.attempts else 0,
			outcome = if state ~= nil then state.status else nil,
			reason = if state ~= nil then state.detail else nil,
		}
		if state == nil then
			continue
		end
		local reports, adopted = state.reports, state.adopted
		local first, last = reports[1], reports[#reports]
		if #reports > 1 and ReportModel.verdictDigest(first) ~= ReportModel.verdictDigest(last) then
			fact(
				"attempt-disagreement",
				b.id,
				("%d attempts produced different verdicts for %s: every attempt is retained below"):format(
					#reports,
					table.concat(ReportModel.verdictDifferences(first, last), ", ")
				)
			)
		end
		if state.attempts > 1 then
			fact(
				"retry-performed",
				b.id,
				("%d attempts were made under the plan's infrastructure retry policy; no correctness verdict was retried"):format(
					state.attempts
				)
			)
		end
		if adopted ~= nil and state.record ~= nil then
			state.record.adopted = true
			if adapter.artifact ~= nil then
				for _, res in adopted.results do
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
			payloads[#payloads + 1] = { id = b.id, report = adopted }
		else
			local st, det = state.status, state.detail
			fact("batch-not-returned", b.id, ("%s: %s"):format(tostring(st), det))
			local suffix: string, status: SyntheticStatus = "faulted", "failed"
			if st == "timed_out" then
				suffix, status = "timed-out", st
			elseif st == "cancelled" then
				suffix, status = st, st
			end
			for _, u in b.units do
				unitReport(u, suffix, status, { message = det })
			end
		end
	end

	if type(stopped) == "string" then
		if STOP_FACT[stopKind] ~= nil then
			fact(STOP_FACT[stopKind], selected.id, stopped)
		end
		for _, b in batches do
			if run.states[b.index] ~= nil then
				continue
			end
			for _, u in b.units do
				if stopKind == "fail-fast" then
					unitReport(u, "not-dispatched", "skipped", { skipReason = stopped })
				else
					local status: SyntheticStatus = if stopKind == "run-deadline" then "timed_out" else "cancelled"
					unitReport(u, "not-dispatched", status, { message = stopped })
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
			local id = ("execution:%s:%s"):format(entry.code, entry.subject)
			synthesize(("fact-%d"):format(i), id, entry.code, "failed", { message = entry.detail })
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
