--!strict

local createCases = require "@self/case"
local Assess = require "@self/assess"
local Check = require "@self/check"
local Measure = require "@self/measure"
local Store = require "@self/store"
local Types = require "@self/types"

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

local function membersClean(members: { Result }): boolean
	for _, m in members do
		if m.failure ~= nil or #m.invalid > 0 or not phasesClean(m.phases) then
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
	local res = Measure.measure(spec, clock, started, setupErr)
	if setupErr ~= nil then
		res.attempts = 0
	end
	for attempt = 2, 3 do
		if res.failure ~= nil or not onlyYardstick(res.invalid, true) or not phasesClean(res.phases) then
			break
		end
		res = Measure.measure(spec, clock, started, nil)
		res.attempts = attempt
	end
	if spec.teardown ~= nil then
		local ok, err: unknown = pcall(spec.teardown)
		if not ok and res.failure == nil then
			res.failure = "teardown raised: " .. tostring(err)
		end
	end
	Assess.judgeResult(spec, res)
	res.elapsedSeconds = math.max(0, clock() - started)
	return res
end

local function collectOnce(col: Collection): CollectionResult
	local tool, clock = col.yardstick, col.clock or os.clock
	local scale = Types.SCALE[col.benchmarks[1].unit]
	local bef: { number }, aft: { number }, results: { Result }, inv: { Invalid } = {}, {}, {}, {}
	local failure = Measure.timeYardstick(clock, scale, tool, bef)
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
		failure = Measure.timeYardstick(clock, scale, tool, aft)
		if failure == nil then
			local st = Assess.yStats(bef, aft)
			inv = Assess.yardstickIssues(tool, st)
			for i, r in results do
				local m = col.benchmarks[i]
				r.yardstickBefore, r.yardstickAfter = table.clone(bef), table.clone(aft)
				local probs = Assess.mismatches(m)
				if #probs > 0 then
					Assess.addInvalid(r.invalid, "baseline_mismatch", table.concat(probs, "; "))
				end
				r.comparison = Assess.comparisonOf(m, m.baseline, r.summary, r.samples, st)
				if m.phases ~= nil then
					for j, e in r.phases do
						e.comparison = Assess.comparisonOf(m, m.phases[j].baseline, e.summary, e.samples, st)
					end
				end
				if #inv == 0 then
					Assess.judgeResult(m, r)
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
	while
		#attempts < allowed
		and res.failure == nil
		and #res.invalid > 0
		and onlyYardstick(res.invalid, false)
		and membersClean(res.results)
	do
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
