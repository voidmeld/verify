--!strict

local createCases = require "@self/case"
local Check = require "@self/check"
local Store = require "@self/store"
local Types = require "@self/types"
local Performance = require "./core/performance"

export type Stored = Store.Stored
export type StoredMeasurement = Store.StoredMeasurement
export type CompareRule = Store.Rule
export type CompareOptions = Store.CompareOptions
export type CollectionAttempt = Types.CollectionAttempt
export type CompareMetric = Store.CompareMetric
export type SpreadOptions = Store.SpreadOptions
export type SpreadMetric = Store.SpreadMetric
export type Noise = Store.Noise
export type SpreadSummary = Store.SpreadSummary
export type Unit = Types.Unit
export type Clock = Types.Clock
export type Metric = Types.Metric
export type HeapReading = Types.HeapReading
export type Budget = Types.Budget
export type Yardstick = Types.Yardstick
export type DriftBase = Types.DriftBase
export type Baseline = Types.Baseline
export type YardstickStatistic = Types.YardstickStatistic
export type Floor = Types.Floor
export type Heap = Types.Heap
export type HostLoad = Types.HostLoad
export type Host = Types.Host
export type Judgment = Types.Judgment
export type Sampler = Types.Sampler
export type WarmupScope = Types.WarmupScope
export type Phase = Types.Phase
export type Spec = Types.Spec
export type Collection = Types.Collection
export type InvalidReason = Types.InvalidReason
export type Invalid = Types.Invalid
export type Comparison = Types.Comparison
export type PhaseResult = Types.PhaseResult
export type Result = Types.Result
export type CollectionResult = Types.CollectionResult

type YStats = { b50: number, a50: number, b95: number, a95: number, c50: number, spread: number? }

local HEAP_ERR = "the heap probe did not return a finite non-negative reading"

local function addInvalid(list: { Invalid }, reason: InvalidReason, detail: string)
	table.insert(list, { reason = reason, detail = detail })
end

local function nRank(sorted: { number }, pct: number): number
	return sorted[math.min(#sorted, math.max(1, math.ceil(#sorted * pct / 100)))]
end

local function spreadOf(p50: number?, p95: number?): number?
	if p50 == nil or p95 == nil then
		return nil
	end
	return if p50 == 0 then (if p95 == 0 then 0 else math.huge) else (p95 - p50) / p50
end

local function yStats(before: { number }, after: { number }): YStats?
	if #before == 0 or #after == 0 then
		return nil
	end
	local bs, as, comb = table.clone(before), table.clone(after), table.clone(before)
	for _, v in after do
		table.insert(comb, v)
	end
	table.sort(bs)
	table.sort(as)
	table.sort(comb)
	local c50 = nRank(comb, 50)
	return {
		b50 = nRank(bs, 50),
		a50 = nRank(as, 50),
		b95 = nRank(bs, 95),
		a95 = nRank(as, 95),
		c50 = c50,
		spread = spreadOf(c50, nRank(comb, 95)),
	}
end

local function metricValue(s: Performance.Summary, m: Metric): number?
	return if m == "mean" then s.mean elseif m == "p50" then s.p50 elseif m == "p95" then s.p95 else s.p99
end

local function summaryOf(spec: Spec, samples: { number }, phase: string?): Performance.Summary
	local sig = spec.signal or spec.name
	return Performance.summarize {
		samples = samples,
		unit = spec.unit,
		percentiles = spec.percentiles,
		context = {
			environment = spec.environment.observed,
			signal = if phase ~= nil then `{sig}/{phase}` else sig,
			timing = "observed",
		},
	}
end

local function checkSpread(list: { Invalid }, sp: number?, maxSp: number?, phase: string?)
	if maxSp ~= nil and sp ~= nil and sp > maxSp then
		local sc = if phase ~= nil then `of phase {phase} ` else ""
		addInvalid(
			list,
			"unstable",
			("relative spread (p95-p50)/p50 %swas %.3f, above the allowed %.3f"):format(sc, sp, maxSp)
		)
	end
end

local function yardstickIssues(tool: Yardstick, st: YStats?): { Invalid }
	local out: { Invalid } = {}
	if st == nil then
		return out
	end
	if st.spread ~= nil and st.spread > tool.maxSpread then
		addInvalid(
			out,
			"yardstick_unstable",
			("yardstick spread was %.3f, above the allowed %.3f"):format(st.spread, tool.maxSpread)
		)
	end
	local stat: YardstickStatistic = tool.driftStatistic or "median"
	local first, last = if stat == "p95" then st.b95 else st.b50, if stat == "p95" then st.a95 else st.a50
	local base = if tool.driftBase == "mean" then (first + last) / 2 else first
	local drift = if base == 0 then (if last == first then 0 else math.huge) else math.abs(last - first) / base
	if drift > tool.maxDrift then
		addInvalid(
			out,
			"yardstick_drift",
			("yardstick %s moved %.3f between the start and end, above the allowed %.3f"):format(
				stat,
				drift,
				tool.maxDrift
			)
		)
	end
	return out
end

local function timeYardstick(clock: Clock, scale: number, tool: Yardstick, into: { number }): string?
	local iters, warm = tool.iterations or 1, tool.warmup or 0
	local function batch()
		for _ = 1, iters do
			tool.run()
		end
	end
	for i = 1, warm + tool.samples do
		local t0 = if i > warm then clock() else 0
		local ok, err: unknown = pcall(batch)
		if not ok then
			return "workload raised: " .. tostring(err)
		end
		if i > warm then
			local dt = clock() - t0
			if dt ~= dt or dt < 0 or dt == math.huge then
				return "the clock produced an invalid yardstick duration"
			end
			table.insert(into, dt * scale / iters)
		end
	end
	return nil
end

local function readHeap(h: Heap): number?
	local ok, v = pcall(h.probe)
	return if ok and type(v) == "number" and v == v and v >= 0 and v < math.huge then v else nil
end

local function contention(host: Host?, moment: string): Invalid?
	if host == nil then
		return nil
	end
	local ok, r = pcall(host.load)
	if not ok or type(r) ~= "table" then
		return nil
	end
	local avg, cores = r.average, r.cores
	if
		type(avg) ~= "number"
		or type(cores) ~= "number"
		or not (avg >= 0 and avg < math.huge and cores > 0 and cores < math.huge)
	then
		return nil
	end
	local lim = cores * (host.maximumLoadPerCore or 1)
	if avg <= lim then
		return nil
	end
	return {
		reason = "host_contended",
		detail = ("load %.2f on %g cores %s, above the allowed %.2f; rerun when the host is quiet"):format(
			avg,
			cores,
			moment,
			lim
		),
	}
end

local function comparisonOf(
	spec: Spec,
	base: Baseline?,
	sum: Performance.Summary,
	samples: { number },
	st: YStats?
): Comparison?
	if base == nil or #samples == 0 or base.unit ~= spec.unit then
		return nil
	end
	local rec = if base.value ~= nil
		then base.value
		else metricValue(summaryOf(spec, assert(base.samples)), base.metric)
	local val = metricValue(sum, base.metric)
	if rec == nil or val == nil then
		return nil
	end
	local norm, ref, obs = base.yardstick ~= nil, rec, val
	if norm then
		local cur = if st == nil then 0 elseif base.yardstickStatistic == "p95" then (st.b95 + st.a95) / 2 else st.c50
		if cur <= 0 then
			return nil
		end
		ref, obs = rec / assert(base.yardstick), val / cur
	elseif base.environment ~= spec.environment.observed then
		return nil
	end
	local lim, fl, floored = ref * (1 + base.tolerance), base.floor, false
	if fl ~= nil then
		local fm: Metric = fl.metric or base.metric
		local fo = metricValue(sum, fm)
		local fr = fl.recorded
			or (if base.samples ~= nil then metricValue(summaryOf(spec, base.samples), fm) else base.value)
		floored = fo ~= nil and fr ~= nil and fo <= fl.limit and fr <= fl.limit
	end
	return {
		metric = base.metric,
		observed = obs,
		baseline = ref,
		limit = lim,
		regressed = obs > lim and not floored,
		normalized = norm,
		floored = floored,
	}
end

local function mismatches(spec: Spec): { string }
	local out: { string } = {}
	local function checkOne(b: Baseline?, pre: string)
		if b == nil then
			return
		end
		if spec.acceptedBaselines ~= nil and table.find(spec.acceptedBaselines, b.identity) == nil then
			table.insert(out, pre .. ("baseline identity %q is not accepted"):format(b.identity))
		end
		if b.yardstick == nil and b.environment ~= spec.environment.observed then
			table.insert(
				out,
				pre
					.. ("baseline was recorded in %q, not the observed %q"):format(
						b.environment,
						spec.environment.observed
					)
			)
		end
		if b.unit ~= spec.unit then
			table.insert(out, `{pre}baseline unit {b.unit} differs from {spec.unit}`)
		end
	end
	checkOne(spec.baseline, "")
	if spec.phases ~= nil then
		for _, p in spec.phases do
			checkOne(p.baseline, `phase {p.name}: `)
		end
	end
	return out
end

local function phaseResult(spec: Spec, p: Phase, samples: { number }, ser: Performance.Series, st: YStats?): PhaseResult
	local sum = summaryOf(spec, samples, p.name)
	local sp, inv: { Invalid } = spreadOf(sum.p50, sum.p95), {}
	checkSpread(inv, sp, p.maxSpread, p.name)
	return {
		name = p.name,
		measurement = `{spec.name}/{p.name}`,
		samples = samples,
		summary = sum,
		spread = sp,
		invalid = inv,
		comparison = comparisonOf(spec, p.baseline, sum, samples, st),
		series = ser,
	}
end

local function judgeResult(spec: Spec, res: Result)
	if res.failure ~= nil or #res.invalid > 0 or #res.samples ~= spec.samples then
		return
	end
	local bSum: Performance.Summary?, aSum: Performance.Summary? = nil, nil
	local function ask(
		fn: ((view: Judgment) -> string?)?,
		phase: string?,
		s: { number },
		sum: Performance.Summary,
		ser: Performance.Series
	): string?
		if fn == nil then
			return nil
		end
		if bSum == nil or aSum == nil then
			bSum, aSum = summaryOf(spec, res.yardstickBefore), summaryOf(spec, res.yardstickAfter)
		end
		local ok, v = pcall(fn, {
			phase = phase,
			samples = table.clone(s),
			summary = sum,
			series = ser,
			unit = spec.unit,
			yardstickBefore = table.clone(res.yardstickBefore),
			yardstickAfter = table.clone(res.yardstickAfter),
			yardstickBeforeSummary = assert(bSum),
			yardstickAfterSummary = assert(aSum),
			heap = res.heap,
		})
		if not ok then
			res.failure = "judge raised: " .. tostring(v)
			return nil
		end
		return if v ~= nil then tostring(v) else nil
	end
	res.judgment = ask(spec.judge, nil, res.samples, res.summary, res.series)
	if spec.phases ~= nil then
		for i, e in res.phases do
			if #e.invalid == 0 then
				e.judgment = ask(spec.phases[i].judge, spec.phases[i].name, e.samples, e.summary, e.series)
			end
		end
	end
end

local function samplerFor(into: Performance.Series?): Sampler
	return {
		series = function(name: string, values: { number })
			assert(type(name) == "string" and string.find(name, "%S") ~= nil, "a series needs a name")
			assert(type(values) == "table", "a series holds an array of numbers")
			Performance.checkSeries { [name] = { values } }
			if into ~= nil then
				local runs = into[name] or {}
				into[name] = runs
				table.insert(runs, table.clone(values))
			end
		end,
	}
end

local noopSampler = samplerFor(nil)

local function measure(spec: Spec, clock: Clock, started: number): Result
	local scale, iters, phases: { Phase } = Types.SCALE[spec.unit], spec.iterations or 1, spec.phases or {}
	local samples: { number }, series: Performance.Series = {}, {}
	local workSampler = samplerFor(series)
	local pSamples: { { number } }, pSeries: { Performance.Series }, pSamplers: { Sampler } = {}, {}, {}
	for i in phases do
		local ps: Performance.Series = {}
		pSamples[i], pSeries[i], pSamplers[i] = {}, ps, samplerFor(ps)
	end
	local yBefore: { number }, yAfter: { number }, inv: { Invalid } = {}, {}, {}
	local failure: string?, warmupRuns, heapBefore: number? = nil, 0, nil

	local function finish(): Result
		local st, sum = yStats(yBefore, yAfter), summaryOf(spec, samples)
		local sp, entries: { PhaseResult } = spreadOf(sum.p50, sum.p95), {}
		for i, p in phases do
			table.insert(entries, phaseResult(spec, p, pSamples[i], pSeries[i], st))
		end
		checkSpread(inv, sp, spec.maxSpread, nil)
		if spec.yardstick ~= nil then
			for _, iss in yardstickIssues(spec.yardstick, st) do
				table.insert(inv, iss)
			end
		end
		return {
			attempts = 1,
			name = spec.name,
			unit = spec.unit,
			samples = samples,
			phases = entries,
			series = series,
			warmupRuns = warmupRuns,
			iterations = iters,
			yardstickBefore = yBefore,
			yardstickAfter = yAfter,
			summary = sum,
			spread = sp,
			invalid = inv,
			comparison = comparisonOf(spec, spec.baseline, sum, samples, st),
			failure = failure,
			elapsedSeconds = math.max(0, clock() - started),
		}
	end

	local acc = spec.environment.accepted
	if acc ~= nil and table.find(acc, spec.environment.observed) == nil then
		addInvalid(
			inv,
			"environment_mismatch",
			("observed environment %q is not among the accepted %s"):format(
				spec.environment.observed,
				table.concat(acc, ", ")
			)
		)
	end
	local probs = mismatches(spec)
	if #probs > 0 then
		addInvalid(inv, "baseline_mismatch", table.concat(probs, "; "))
	end
	if #inv > 0 then
		return finish()
	end
	local busy = contention(spec.host, "before the samples")
	if busy ~= nil then
		table.insert(inv, busy)
		return finish()
	end

	local function checkCall(ok: boolean, err: unknown): boolean
		if not ok then
			failure = "workload raised: " .. tostring(err)
			return false
		end
		return true
	end

	local function runBody(state: unknown, rec: boolean, fullSample: boolean): boolean
		local ok = true
		if spec.phases ~= nil then
			local durs: { number } = {}
			for i, p in phases do
				local t0 = if rec then clock() else 0
				ok = checkCall(pcall(p.run, state, if rec then pSamplers[i] else noopSampler))
				if not ok then
					break
				end
				if rec then
					local dt = clock() - t0
					if dt ~= dt or dt < 0 or dt == math.huge then
						failure, ok = "the clock produced an invalid sample duration", false
						break
					end
					durs[i] = dt * scale
				end
			end
			if ok and rec then
				local total = 0
				for i, d in durs do
					table.insert(pSamples[i], d)
					total += d
				end
				table.insert(samples, total)
			end
		else
			local work, tools, t0 =
				assert(spec.workload), if rec then workSampler else noopSampler, if rec then clock() else 0
			for _ = 1, if rec then iters else 1 do
				ok = checkCall(pcall(work, state, tools))
				if not ok then
					break
				end
			end
			if ok and spec.finalize ~= nil and fullSample then
				ok = checkCall(pcall(spec.finalize, state, tools))
			end
			if ok and rec then
				local dt = clock() - t0
				if dt ~= dt or dt < 0 or dt == math.huge then
					failure, ok = "the clock produced an invalid sample duration", false
				else
					table.insert(samples, dt / iters * scale)
				end
			end
		end
		return ok
	end

	local function runSample(rec: boolean): boolean
		local state: unknown = nil
		if spec.beforeSample ~= nil then
			local ok, val: unknown = pcall(spec.beforeSample)
			if not checkCall(ok, val) then
				return false
			end
			state = val
		end
		local ok = runBody(state, rec, rec or spec.warmupScope == "sample")
		if spec.afterSample ~= nil then
			local prior = failure
			local tail = if not rec then noopSampler elseif spec.phases ~= nil then pSamplers[#phases] else workSampler
			local rel = checkCall(pcall(spec.afterSample, state, tail))
			failure = prior or failure
			ok = ok and rel
		end
		return ok
	end

	for _ = 1, spec.warmup do
		if not (if spec.warmupScope == "sample" then runSample(false) else runBody(nil, false, false)) then
			return finish()
		end
		warmupRuns += 1
	end
	local heap = spec.heap
	if heap ~= nil then
		heapBefore = readHeap(heap)
		if heapBefore == nil then
			addInvalid(inv, "heap_unsupported", HEAP_ERR)
			return finish()
		end
	end
	local tool = spec.yardstick
	if tool ~= nil then
		failure = timeYardstick(clock, scale, tool, yBefore)
		if failure ~= nil then
			return finish()
		end
	end
	for _ = 1, spec.samples do
		if spec.deadlineSeconds ~= nil and clock() - started >= spec.deadlineSeconds then
			addInvalid(
				inv,
				"deadline_exceeded",
				`the {spec.deadlineSeconds} second deadline elapsed after {#samples} of {spec.samples} samples`
			)
			local aft = contention(spec.host, "after the samples")
			if aft ~= nil then
				table.insert(inv, aft)
			end
			return finish()
		end
		if not runSample(true) then
			return finish()
		end
	end
	local aft = contention(spec.host, "after the samples")
	if aft ~= nil then
		table.insert(inv, aft)
	end
	if tool ~= nil then
		failure = timeYardstick(clock, scale, tool, yAfter)
		if failure ~= nil then
			return finish()
		end
	end
	local res = finish()
	if heap ~= nil and failure == nil and #samples == spec.samples and heapBefore ~= nil then
		local afterHeap = readHeap(heap)
		if afterHeap ~= nil then
			res.heap = { before = heapBefore, after = afterHeap, growth = afterHeap - heapBefore, unit = heap.unit }
		else
			addInvalid(res.invalid, "heap_unsupported", HEAP_ERR)
		end
	end
	return res
end

local function onlyYardstick(issues: { Invalid }, requireDrift: boolean): boolean
	local drifted = not requireDrift
	for _, iss in issues do
		if iss.reason == "yardstick_drift" then
			drifted = true
		elseif iss.reason ~= "yardstick_unstable" then
			return false
		end
	end
	return drifted
end

local function phasesClean(phases: { PhaseResult }): boolean
	for _, p in phases do
		if #p.invalid > 0 then
			return false
		end
	end
	return true
end

local function run(spec: Spec): Result
	Check.check(spec)
	local clock: Clock = spec.clock or os.clock
	local started, setupErr: string? = clock(), nil
	if spec.setup ~= nil then
		local ok, err: unknown = pcall(spec.setup)
		if not ok then
			setupErr = "setup raised: " .. tostring(err)
		end
	end
	local res: Result
	if setupErr ~= nil then
		local entries: { PhaseResult } = {}
		for _, p in spec.phases or {} do
			table.insert(entries, phaseResult(spec, p, {}, {}, nil))
		end
		local blank: Result = {
			attempts = 0,
			name = spec.name,
			unit = spec.unit,
			samples = {},
			phases = entries,
			series = {},
			warmupRuns = 0,
			iterations = spec.iterations or 1,
			yardstickBefore = {},
			yardstickAfter = {},
			summary = summaryOf(spec, {}),
			invalid = {},
			failure = setupErr,
			elapsedSeconds = 0,
		}
		res = blank
	else
		res = measure(spec, clock, started)
		for attempt = 2, 3 do
			if res.failure ~= nil or not onlyYardstick(res.invalid, true) or not phasesClean(res.phases) then
				break
			end
			res = measure(spec, clock, started)
			res.attempts = attempt
		end
	end
	if spec.teardown ~= nil then
		local ok, err: unknown = pcall(spec.teardown)
		if not ok and res.failure == nil then
			res.failure = "teardown raised: " .. tostring(err)
		end
	end
	judgeResult(spec, res)
	res.elapsedSeconds = math.max(0, clock() - started)
	return res
end

local function collectOnce(col: Collection): CollectionResult
	local tool, clock = col.yardstick, col.clock or os.clock
	local scale = Types.SCALE[col.benchmarks[1].unit]
	local bef: { number }, aft: { number }, results: { Result }, inv: { Invalid } = {}, {}, {}, {}
	local failure = timeYardstick(clock, scale, tool, bef)
	if failure == nil then
		for _, m in col.benchmarks do
			local copy = table.clone(m)
			copy.baseline, copy.judge, copy.clock = nil, nil, m.clock or clock
			if m.phases ~= nil then
				local stripped: { Phase } = {}
				for _, p in m.phases do
					local q = table.clone(p)
					q.baseline, q.judge = nil, nil
					table.insert(stripped, q)
				end
				copy.phases = stripped
			end
			table.insert(results, run(copy))
		end
		failure = timeYardstick(clock, scale, tool, aft)
		if failure == nil then
			local st = yStats(bef, aft)
			inv = yardstickIssues(tool, st)
			for i, r in results do
				local m = col.benchmarks[i]
				r.yardstickBefore, r.yardstickAfter = table.clone(bef), table.clone(aft)
				local probs = mismatches(m)
				if #probs > 0 then
					addInvalid(r.invalid, "baseline_mismatch", table.concat(probs, "; "))
				end
				r.comparison = comparisonOf(m, m.baseline, r.summary, r.samples, st)
				if m.phases ~= nil then
					for j, e in r.phases do
						e.comparison = comparisonOf(m, m.phases[j].baseline, e.summary, e.samples, st)
					end
				end
				if #inv == 0 then
					judgeResult(m, r)
				end
			end
		end
	end
	return {
		name = col.name,
		results = results,
		yardstickBefore = bef,
		yardstickAfter = aft,
		invalid = inv,
		failure = failure,
	}
end

local function collect(col: Collection): CollectionResult
	Check.checkCollection(col)
	local res, allowed = collectOnce(col), col.calibrationAttempts or 1
	if allowed < 2 then
		return res
	end
	local attempts: { CollectionAttempt } = { table.clone(res) }
	while #attempts < allowed and res.failure == nil and #res.invalid > 0 and onlyYardstick(res.invalid, false) do
		local clean = true
		for _, m in res.results do
			if m.failure ~= nil or #m.invalid > 0 or not phasesClean(m.phases) then
				clean = false
				break
			end
		end
		if not clean then
			break
		end
		res = collectOnce(col)
		table.insert(attempts, table.clone(res))
	end
	res.attempts = attempts
	return res
end

local cases = createCases(run, collect)

return {
	store = Store.store,
	storeReport = Store.storeReport,
	decode = Store.decode,
	compare = Store.compare,
	spread = Store.spread,
	check = Check.check,
	checkCollection = Check.checkCollection,
	run = run,
	case = cases.case,
	collect = collect,
	collection = cases.collection,
	limits = cases.limits,
}
