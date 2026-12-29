--!strict

local Performance = require "../core/performance"
local Types = require "./types"

type Baseline = Types.Baseline
type Comparison = Types.Comparison
type Invalid = Types.Invalid
type InvalidReason = Types.InvalidReason
type Judgment = Types.Judgment
type Metric = Types.Metric
type Phase = Types.Phase
type PhaseResult = Types.PhaseResult
type Result = Types.Result
type Spec = Types.Spec
type Yardstick = Types.Yardstick
type YardstickStatistic = Types.YardstickStatistic
export type YStats = { b50: number, a50: number, b95: number, a95: number, c50: number, spread: number? }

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

return {
	addInvalid = addInvalid,
	yStats = yStats,
	yardstickIssues = yardstickIssues,
	summaryOf = summaryOf,
	spreadOf = spreadOf,
	checkSpread = checkSpread,
	comparisonOf = comparisonOf,
	mismatches = mismatches,
	phaseResult = phaseResult,
	judgeResult = judgeResult,
}
