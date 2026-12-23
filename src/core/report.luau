--!strict
local Types = require "./types"
local Shape = require "./shape"
local Operations = require "./operations"
local Performance = require "./performance"
local Matchers = require "./matchers"
local Provenance = require "./provenance"

type CaseResult = Types.CaseResult
type Origin = Types.Origin
type Report = Types.Report
type StepStatus = "passed" | "failed" | "timed_out" | "cancelled" | "unsupported"
type Outcome = Types.FailureOutcome

local SCHEMA_VERSION = 1
local STATUSES: { [string]: Types.Status } = {
	passed = "passed",
	failed = "failed",
	skipped = "skipped",
	unsupported = "unsupported",
	timed_out = "timed_out",
	cancelled = "cancelled",
}
local PHASES: { [string]: Types.FailurePhase } = {
	load = "load",
	registration = "registration",
	setup = "setup",
	case = "case",
	step = "step",
	teardown = "teardown",
	cleanup = "cleanup",
	executor = "executor",
}
local OUTCOMES: { [string]: Outcome } = { failed = "failed", timed_out = "timed_out", cancelled = "cancelled" }
local STEP_STATUS: { [string]: StepStatus } = {
	passed = "passed",
	failed = "failed",
	timed_out = "timed_out",
	cancelled = "cancelled",
	unsupported = "unsupported",
}
local NEEDS_FAILURE: { [string]: boolean } = { failed = true, timed_out = true, cancelled = true }

local ensure, copyStrings, copyEnv = Shape.ensure, Shape.copyStrings, Shape.stringMap
local checkedNum, req, opt = Shape.checkedNumber, Shape.requiredString, Shape.optionalString
local nonnegNum, enumVal, sortedKeys = Shape.nonnegativeNumber, Shape.enumValue, Shape.sortedKeys

local function isNum(v: unknown): boolean
	return type(v) == "number"
end
local function copyOrigin(v: unknown, l: string): Origin
	local r = Shape.record(v, l)
	return {
		executor = req(r.executor, l .. ".executor"),
		environment = copyEnv(r.environment, l .. ".environment"),
		capabilities = copyStrings(r.capabilities, l .. ".capabilities"),
	}
end
local function copyFailures(v: unknown, l: string): { Types.Failure }
	return Shape.denseRecords(v, l, "failure", function(r): Types.Failure
		return {
			phase = enumVal(r.phase, PHASES, l, "phase", "failure phase"),
			outcome = enumVal(r.outcome, OUTCOMES, l, "outcome", "failure outcome"),
			message = req(r.message, l .. ".message"),
		}
	end)
end
local function copySteps(v: unknown, l: string): { Types.StepResult }
	return Shape.denseRecords(v, l, "step", function(r): Types.StepResult
		return {
			name = req(r.name, l .. ".name"),
			actor = opt(r.actor, l .. ".actor"),
			status = enumVal(r.status, STEP_STATUS, l, "status", "step status"),
			durationMicros = nonnegNum(r.durationMicros, l .. ".durationMicros"),
			message = opt(r.message, l .. ".message"),
		}
	end)
end
local function copyArtifacts(v: unknown, l: string): { Types.Artifact }
	return Shape.denseRecords(v, l, "artifact", function(r): Types.Artifact
		local id = Provenance.identity(r, l)
		return {
			name = req(r.name, l .. ".name"),
			reference = req(r.reference, l .. ".reference"),
			mediaType = opt(r.mediaType, l .. ".mediaType"),
			sha256 = id.sha256,
			size = id.size,
			provenance = id.provenance,
			content = opt(r.content, l .. ".content"),
		}
	end)
end
local function fields(v: unknown): { [string]: unknown }
	return Shape.record(v, "evidence")
end
local function rows(v: unknown)
	assert(type(v) == "table" and Shape.denseRows(v, #v), "evidence requires a dense array")
	return v
end
local function optBound(v: unknown): number?
	if v == nil then
		return nil
	end
	assert(Shape.finiteNonnegative(v), "invalid performance bound")
	return checkedNum(v)
end
local function copyEvidence(v: unknown, steps: { Types.StepResult }): Types.Evidence?
	if v == nil then
		return nil
	end
	local raw = fields(v)
	local function step(i: unknown): number
		assert(
			Shape.nonnegativeInteger(i) and checkedNum(i) >= 1 and steps[checkedNum(i)] ~= nil,
			"evidence needs a recorded step"
		)
		return checkedNum(i)
	end
	local obs, cps, revs, meas = {}, {}, {}, {}
	local cpSet: { [string]: boolean } = {}
	for _, item in rows(raw.observations) do
		local r = fields(item)
		assert(r.kind == "action" or r.kind == "query", "invalid observation kind")
		obs[#obs + 1] = {
			step = step(r.step),
			kind = r.kind,
			actor = req(r.actor, "actor"),
			name = req(r.name, "name"),
			value = Operations.snapshot(r.value),
			input = Operations.snapshot(r.input),
		}
	end
	for _, item in rows(raw.checkpoints) do
		local r = fields(item)
		local arts = copyArtifacts(r.artifacts, "checkpoint artifacts")
		assert(#arts > 0, "checkpoint needs evidence")
		local actor, name = req(r.actor, "actor"), req(r.name, "name")
		local key = actor .. "\0" .. name
		assert(not cpSet[key], "duplicate checkpoint")
		cpSet[key] = true
		cps[#cps + 1] = { step = step(r.step), actor = actor, name = name, artifacts = arts }
	end
	for _, item in rows(raw.reviews) do
		local r = fields(item)
		local actor, cp = req(r.actor, "actor"), req(r.checkpoint, "checkpoint")
		assert(cpSet[actor .. "\0" .. cp], "review needs bound checkpoint")
		local j = fields(r.judgment)
		assert(j.status == "passed" or j.status == "failed" or j.status == "unreviewed", "invalid judgment status")
		local b = Provenance.reviewBinding(r, "review")
		revs[#revs + 1] = {
			kind = b.kind,
			judged = b.judged,
			step = step(r.step),
			actor = actor,
			checkpoint = cp,
			criterion = req(r.criterion, "criterion"),
			judgment = { status = j.status, reviewer = req(j.reviewer, "reviewer"), detail = req(j.detail, "detail") },
		}
	end
	for _, item in rows(raw.measurements) do
		local r = fields(item)
		local inp, lim = fields(r.input), fields(r.limits)
		local ctx = fields(inp.context)
		assert(ctx.timing == "observed" or ctx.timing == "simulated", "invalid timing")
		local series: Performance.Series? = nil
		if inp.series ~= nil then
			local col: Performance.Series = {}
			series = col
			for name, runs in fields(inp.series) do
				local cr: { { number } } = {}
				for _, run in rows(runs) do
					cr[#cr + 1] = Shape.denseNumbers(run, isNum, "invalid series value")
				end
				col[name] = cr
			end
		end
		local cInp: Performance.Input = {
			samples = Shape.denseNumbers(inp.samples, Shape.finiteNonnegative, "invalid performance sample"),
			unit = req(inp.unit, "unit"),
			threshold = optBound(inp.threshold),
			percentiles = if inp.percentiles ~= nil
				then Shape.denseNumbers(inp.percentiles, isNum, "invalid performance percentile")
				else nil,
			series = series,
			context = {
				environment = req(ctx.environment, "environment"),
				signal = req(ctx.signal, "signal"),
				timing = ctx.timing,
			},
		}
		assert(Shape.nonnegativeInteger(lim.minimumSamples), "invalid minimum samples")
		local cLim: Performance.Limits = {
			unit = req(lim.unit, "unit"),
			minimumSamples = checkedNum(lim.minimumSamples),
			p50 = optBound(lim.p50),
			p95 = optBound(lim.p95),
			p99 = optBound(lim.p99),
			maximum = optBound(lim.maximum),
			threshold = optBound(lim.threshold),
			aboveThresholdRatio = optBound(lim.aboveThresholdRatio),
			measureOnly = if lim.measureOnly == true then true else nil,
		}
		local ev = Performance.evaluate(Performance.summarize(cInp), cLim)
		assert(Matchers.deepEqual(ev, r.evaluation), "performance evaluation mismatch")
		meas[#meas + 1] = {
			step = step(r.step),
			actor = req(r.actor, "actor"),
			name = req(r.name, "name"),
			input = cInp,
			limits = cLim,
			evaluation = ev,
		}
	end
	return { observations = obs, checkpoints = cps, reviews = revs, measurements = meas }
end
local function copyResult(v: unknown, l: string): CaseResult
	local r = Shape.record(v, l)
	local status = enumVal(r.status, STATUSES, l, "status", "status")
	local failures, steps = copyFailures(r.failures, l .. ".failures"), copySteps(r.steps, l .. ".steps")
	local evidence = copyEvidence(r.evidence, steps)
	local missing = copyStrings(r.missingCapabilities, l .. ".missingCapabilities")
	if status == "passed" and evidence then
		for _, rev in evidence.reviews do
			assert(rev.judgment.status == "passed", "passed case has unsatisfied review")
		end
		for _, m in evidence.measurements do
			assert(m.evaluation.status == "passed", "passed case has unsatisfied measurement")
		end
	end
	ensure(not NEEDS_FAILURE[status] or #failures > 0, ("%s is %s but records no failure"):format(l, status), 3)
	ensure(
		NEEDS_FAILURE[status] or #failures == 0,
		("%s is %s but records %d failure(s)"):format(l, status, #failures),
		3
	)
	ensure(status ~= "skipped" or r.skipReason ~= nil, l .. " is skipped but names no reason", 3)
	ensure(status ~= "unsupported" or #missing > 0, l .. " is unsupported but names no missing capability", 3)
	return {
		id = req(r.id, l .. ".id"),
		source = opt(r.source, l .. ".source"),
		path = copyStrings(r.path, l .. ".path"),
		name = req(r.name, l .. ".name"),
		status = status,
		durationMicros = nonnegNum(r.durationMicros, l .. ".durationMicros"),
		failures = failures,
		steps = steps,
		artifacts = copyArtifacts(r.artifacts, l .. ".artifacts"),
		evidence = evidence,
		limitations = copyStrings(r.limitations, l .. ".limitations"),
		missingCapabilities = missing,
		skipReason = opt(r.skipReason, l .. ".skipReason"),
		origin = copyOrigin(r.origin, l .. ".origin"),
	}
end
local function counts(results: { CaseResult }): (number, number, number, number, number, number)
	local c: { [string]: number } =
		{ passed = 0, failed = 0, skipped = 0, unsupported = 0, timed_out = 0, cancelled = 0 }
	for _, r in results do
		c[r.status] = (c[r.status] or 0) + 1
	end
	return c.passed, c.failed, c.skipped, c.unsupported, c.timed_out, c.cancelled
end
local function build(
	exec: string,
	env: { [string]: string },
	caps: { string },
	srcs: { Types.ReportSource },
	res: { CaseResult },
	dur: number
): Report
	local p, f, s, u, t, c = counts(res)
	return {
		schemaVersion = SCHEMA_VERSION,
		executor = exec,
		environment = env,
		capabilities = caps,
		sources = srcs,
		results = res,
		passed = p,
		failed = f,
		skipped = s,
		unsupported = u,
		timedOut = t,
		cancelled = c,
		total = #res,
		durationMicros = dur,
	}
end
local function checkCount(k: string, dec: unknown, act: number)
	ensure(dec == act, ("Verify report count %s is %s; expected %d"):format(k, tostring(dec), act), 3)
end
local function decode(v: unknown): Report
	local r = Shape.record(v, "Verify report")
	ensure(
		r.schemaVersion == SCHEMA_VERSION,
		("unsupported Verify report schema major %s; expected %d"):format(tostring(r.schemaVersion), SCHEMA_VERSION)
	)
	ensure(
		type(r.results) == "table" and type(r.sources) == "table",
		"Verify report results and sources must be arrays"
	)
	assert(type(r.results) == "table" and type(r.sources) == "table")
	local results: { CaseResult }, ids: { [string]: boolean } = {}, {}
	for i, item in r.results do
		ensure(type(i) == "number" and i == #results + 1, "Verify report results must be dense")
		local res = copyResult(item, ("results[%d]"):format(checkedNum(i)))
		ensure(not ids[res.id], "Verify report contains duplicate result id: " .. res.id)
		ids[res.id] = true
		results[#results + 1] = res
	end
	local sources: { Types.ReportSource } = {}
	for i, item in r.sources do
		ensure(type(i) == "number" and i == #sources + 1, "Verify report sources must be dense")
		sources[#sources + 1] = copyOrigin(item, ("sources[%d]"):format(checkedNum(i)))
	end
	local rep = build(
		req(r.executor, "executor"),
		copyEnv(r.environment, "environment"),
		copyStrings(r.capabilities, "capabilities"),
		sources,
		results,
		nonnegNum(r.durationMicros, "durationMicros")
	)
	checkCount("passed", r.passed, rep.passed)
	checkCount("failed", r.failed, rep.failed)
	checkCount("skipped", r.skipped, rep.skipped)
	checkCount("unsupported", r.unsupported, rep.unsupported)
	checkCount("timedOut", r.timedOut, rep.timedOut)
	checkCount("cancelled", r.cancelled, rep.cancelled)
	checkCount("total", r.total, rep.total)
	return rep
end
local function sortedCaps(caps: { string }): { string }
	if #caps <= 1 then
		return caps
	end
	local copy = table.clone(caps)
	table.sort(copy)
	return copy
end
local function originKey(o: Origin): string
	local pieces: { string } = { o.executor }
	for _, k in sortedKeys(o.environment) do
		pieces[#pieces + 1] = k .. "=" .. o.environment[k]
	end
	return table.concat(pieces, "\0") .. "\1" .. table.concat(sortedCaps(o.capabilities), "\0")
end
type Acc = {
	results: { CaseResult },
	sources: { Types.ReportSource },
	sourceKeys: { [string]: boolean },
	capabilities: { string },
	capSet: { [string]: boolean },
	ids: { [string]: string },
	dur: number,
}
local function newAcc(): Acc
	return { results = {}, sources = {}, sourceKeys = {}, capabilities = {}, capSet = {}, ids = {}, dur = 0 }
end
local function absorb(into: Acc, rep: Report)
	into.dur += rep.durationMicros
	for _, s in rep.sources do
		local k = originKey(s)
		if not into.sourceKeys[k] then
			into.sourceKeys[k] = true
			into.sources[#into.sources + 1] = s
		end
	end
	for _, cap in rep.capabilities do
		if not into.capSet[cap] then
			into.capSet[cap] = true
			into.capabilities[#into.capabilities + 1] = cap
		end
	end
end
local function finish(into: Acc, exec: string, env: { [string]: string }): Report
	table.sort(into.capabilities)
	return build(exec, copyEnv(env, "merged environment"), into.capabilities, into.sources, into.results, into.dur)
end
local function merge(reports: { Report }, exec: string, env: { [string]: string }): Report
	ensure(exec ~= "", "merged report executor must not be empty")
	local into = newAcc()
	for i, cand in reports do
		local rep = decode(cand)
		absorb(into, rep)
		for _, res in rep.results do
			ensure(into.ids[res.id] == nil, ("cannot merge report %d: duplicate result id %q"):format(i, res.id))
			into.ids[res.id] = tostring(i)
			into.results[#into.results + 1] = res
		end
	end
	return finish(into, exec, env)
end
local function without(rep: Report, dropped: { string }): Report
	local skip: { [string]: boolean } = {}
	for _, id in dropped do
		skip[id] = true
	end
	local src, into = decode(rep), newAcc()
	absorb(into, src)
	for _, res in src.results do
		if not skip[res.id] then
			into.ids[res.id] = "1"
			into.results[#into.results + 1] = res
		end
	end
	return finish(into, src.executor, src.environment)
end
local function compose(payloads: { Types.ShardPayload }, exec: string, env: { [string]: string }): Report
	ensure(exec ~= "", "composed report executor must not be empty")
	local into = newAcc()
	local orig: Origin = { executor = exec, environment = copyEnv(env, "composed environment"), capabilities = {} }
	local shardIds: { [string]: boolean } = {}
	local function fail(sid: string, id: string, name: string, msg: string)
		local chosen, n = id, 2
		while into.ids[chosen] ~= nil do
			chosen = ("%s#%d"):format(id, n)
			n += 1
		end
		into.ids[chosen] = sid
		into.results[#into.results + 1] = {
			id = chosen,
			path = {},
			name = name,
			status = "failed",
			durationMicros = 0,
			failures = { { phase = "executor", outcome = "failed", message = msg } },
			steps = {},
			artifacts = {},
			limitations = {},
			missingCapabilities = {},
			origin = orig,
		}
	end
	for i, p in payloads do
		ensure(type(p) == "table", ("shard payload %d must be a table"):format(i))
		local sid = req(p.id, ("shard payload %d id"):format(i))
		ensure(not shardIds[sid], "duplicate shard id: " .. sid)
		shardIds[sid] = true
		if p.error ~= nil then
			fail(sid, "shard:" .. sid, sid, tostring(p.error))
			continue
		elseif p.report == nil then
			fail(sid, "shard:" .. sid, sid, "shard produced no report")
			continue
		end
		local ok, rep = pcall(decode, p.report)
		if not ok then
			fail(sid, "shard:" .. sid, sid, "undecodable shard payload: " .. tostring(rep))
			continue
		end
		absorb(into, rep)
		for _, res in rep.results do
			local by = into.ids[res.id]
			if by ~= nil then
				fail(
					sid,
					("shard:%s:duplicate:%s"):format(sid, res.id),
					res.name,
					("duplicate result id %q: kept the copy from shard %q; discarded a %s copy from shard %q"):format(
						res.id,
						by,
						res.status,
						sid
					)
				)
				continue
			end
			into.ids[res.id] = sid
			into.results[#into.results + 1] = res
		end
	end
	return finish(into, exec, env)
end
local function canonicalValue(v: unknown): string
	local k = type(v)
	if k == "nil" then
		return "nil"
	elseif k == "string" then
		return string.format("%q", Shape.checkedString(v))
	elseif k == "number" or k == "boolean" then
		return tostring(v)
	end
	assert(type(v) == "table", "invalid evidence value")
	local pieces: { string } = {}
	for key, child in v do
		pieces[#pieces + 1] = canonicalValue(key) .. "=" .. canonicalValue(child)
	end
	table.sort(pieces)
	return "{" .. table.concat(pieces, ",") .. "}"
end
local function canonical(v: unknown): string
	local rep = decode(v)
	local lines: { string } = { ("schema %d"):format(rep.schemaVersion), "executor " .. rep.executor }
	local function add(s: string)
		lines[#lines + 1] = s
	end
	for _, k in sortedKeys(rep.environment) do
		add("env " .. k .. "=" .. rep.environment[k])
	end
	add("capabilities " .. table.concat(sortedCaps(rep.capabilities), ","))
	for _, s in rep.sources do
		local p: { string } = { s.executor }
		for _, k in sortedKeys(s.environment) do
			p[#p + 1] = k .. "=" .. s.environment[k]
		end
		add(("source %s [%s]"):format(table.concat(p, " "), table.concat(sortedCaps(s.capabilities), ",")))
	end
	for _, r in rep.results do
		add(
			("case %s | %s | %s | %s | %s | %s | %s"):format(
				r.id,
				r.status,
				tostring(r.source),
				table.concat(r.path, " > "),
				r.name,
				table.concat(r.missingCapabilities, ","),
				tostring(r.skipReason)
			)
		)
		if r.evidence ~= nil then
			add("  evidence " .. canonicalValue(r.evidence))
		end
		for _, lim in r.limitations do
			add("  limitation " .. lim)
		end
		for _, st in r.steps do
			add(("  step %s | %s | %s | %s"):format(st.name, st.status, tostring(st.actor), tostring(st.message)))
		end
		for _, fl in r.failures do
			add(("  failure %s/%s %s"):format(fl.phase, fl.outcome, fl.message))
		end
		for _, a in r.artifacts do
			add(("  artifact %s %s %s"):format(a.name, a.reference, tostring(a.mediaType)))
		end
	end
	add(
		("counts %d/%d/%d/%d/%d/%d of %d"):format(
			rep.passed,
			rep.failed,
			rep.skipped,
			rep.unsupported,
			rep.timedOut,
			rep.cancelled,
			rep.total
		)
	)
	return table.concat(lines, "\n")
end
local function verdictDigest(rep: Report): string
	local lines: { string } = {}
	for _, r in rep.results do
		lines[#lines + 1] = r.id .. "=" .. r.status
	end
	table.sort(lines)
	return table.concat(lines, ";")
end
local function verdictDifferences(left: Report, right: Report): { string }
	local st: { [string]: string }, diff: { [string]: boolean } = {}, {}
	for _, r in left.results do
		st[r.id] = r.status
	end
	for _, r in right.results do
		if st[r.id] ~= r.status then
			diff[r.id] = true
		end
		st[r.id] = nil
	end
	for id in st do
		diff[id] = true
	end
	return sortedKeys(diff)
end
local function observationParity(leftRep: Report, rightRep: Report): Operations.Parity
	local left, right = decode(leftRep), decode(rightRep)
	local diff = verdictDifferences(left, right)
	local unsup = left.total == 0 or right.total == 0 or left.passed ~= left.total or right.passed ~= right.total
	local other: { [string]: CaseResult } = {}
	for _, r in right.results do
		other[r.id] = r
	end
	for _, r in left.results do
		local p = other[r.id]
		if
			p
			and not Matchers.deepEqual(
				if r.evidence then r.evidence.observations else {},
				if p.evidence then p.evidence.observations else {}
			)
		then
			diff[#diff + 1] = r.id .. ": observations differ"
		end
	end
	return { status = if #diff > 0 then "failed" elseif unsup then "unsupported" else "passed", differences = diff }
end
local function missingCaseIds(selected: { string }, results: { read { read id: string } }): { string }
	local exp: { [string]: boolean } = {}
	for _, id in selected do
		assert(exp[id] == nil, "duplicate selected case: " .. id)
		exp[id] = true
	end
	for _, r in results do
		assert(exp[r.id], "unexpected or repeated case: " .. r.id)
		exp[r.id] = nil
	end
	local missing: { string } = {}
	for _, id in selected do
		if exp[id] then
			missing[#missing + 1] = id
		end
	end
	return missing
end
return {
	SCHEMA_VERSION = SCHEMA_VERSION,
	missingCaseIds = missingCaseIds,
	counts = counts,
	build = build,
	decode = decode,
	merge = merge,
	without = without,
	compose = compose,
	canonical = canonical,
	verdictDigest = verdictDigest,
	verdictDifferences = verdictDifferences,
	observationParity = observationParity,
}
