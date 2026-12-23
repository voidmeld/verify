--!strict

local Performance = require "../core/performance"
local Shape = require "../core/shape"
local Types = require "./types"

type Budget = Types.Budget
type Baseline = Types.Baseline
type Yardstick = Types.Yardstick
type Spec = Types.Spec
type Collection = Types.Collection

local METRICS: { [string]: boolean } = { p50 = true, p95 = true, p99 = true, mean = true }
local YSTATS: { [string]: boolean } = { median = true, p95 = true }
local DBASES: { [string]: boolean } = { first = true, mean = true }
local WSCOPES: { [string]: boolean } = { workload = true, sample = true }
local nonneg, posInt, posFin = Shape.nonnegativeNumber, Shape.positiveInteger, Shape.positiveFinite

local function optNonneg(v: number?, lbl: string)
	if v ~= nil then
		nonneg(v, lbl)
	end
end

local function optFn(v: unknown, lbl: string)
	assert(v == nil or type(v) == "function", lbl .. " must be a function")
end

local function hasText(v: unknown): boolean
	return type(v) == "string" and string.find(v, "%S") ~= nil
end

local function checkBudget(b: Budget?, lbl: string)
	if b ~= nil then
		optNonneg(b.p50, lbl .. "budget.p50")
		optNonneg(b.p95, lbl .. "budget.p95")
		optNonneg(b.p99, lbl .. "budget.p99")
		optNonneg(b.maximum, lbl .. "budget.maximum")
	end
end

local function checkBaseline(b: Baseline?, hasY: boolean, lbl: string)
	if b == nil then
		return
	end
	assert(Types.SCALE[b.unit] ~= nil, lbl .. "baseline unit must be seconds, milliseconds or microseconds")
	assert((b.value == nil) ~= (b.samples == nil), lbl .. "a baseline holds either a value or recorded samples")
	optNonneg(b.value, lbl .. "baseline.value")
	if b.samples ~= nil then
		assert(#b.samples > 0, lbl .. "baseline samples must not be empty")
		for _, v in b.samples do
			nonneg(v, lbl .. "baseline sample")
		end
	end
	nonneg(b.tolerance, lbl .. "baseline.tolerance")
	if b.yardstick ~= nil then
		posFin(b.yardstick, lbl .. "baseline.yardstick")
		assert(hasY, "a yardstick-normalized baseline needs the benchmark to declare a yardstick")
	end
	if b.yardstickStatistic ~= nil then
		assert(YSTATS[b.yardstickStatistic], lbl .. "baseline.yardstickStatistic must be median or p95")
		assert(b.yardstick ~= nil, lbl .. "baseline.yardstickStatistic needs baseline.yardstick")
	end
	local fl = b.floor
	if fl ~= nil then
		nonneg(fl.limit, lbl .. "baseline.floor.limit")
		local fm = fl.metric or b.metric
		assert(METRICS[fm], lbl .. "baseline.floor.metric must be p50, p95, p99 or mean")
		optNonneg(fl.recorded, lbl .. "baseline.floor.recorded")
		assert(
			fl.recorded ~= nil or b.samples ~= nil or fm == b.metric,
			lbl
				.. "baseline.floor needs recorded when its metric differs from the baseline metric and the baseline holds no samples"
		)
	end
	assert(b.identity ~= "" and b.environment ~= "", lbl .. "baseline must name its identity and environment")
end

local function checkYardstick(t: Yardstick)
	assert(type(t.run) == "function", "yardstick needs a run function")
	posInt(t.samples, 0, "yardstick.samples")
	if t.iterations ~= nil then
		posInt(t.iterations, 0, "yardstick.iterations")
	end
	if t.warmup ~= nil then
		nonneg(t.warmup, "yardstick.warmup")
		assert(t.warmup % 1 == 0, "yardstick.warmup must be a whole number")
	end
	nonneg(t.maxSpread, "yardstick.maxSpread")
	nonneg(t.maxDrift, "yardstick.maxDrift")
	assert(t.driftStatistic == nil or YSTATS[t.driftStatistic], "yardstick.driftStatistic must be median or p95")
	assert(t.driftBase == nil or DBASES[t.driftBase], "yardstick.driftBase must be first or mean")
end

local function check(s: Spec, owned: boolean?)
	assert(hasText(s.name), "benchmark needs a name")
	assert(Types.SCALE[s.unit] ~= nil, "benchmark unit must be seconds, milliseconds or microseconds")
	assert(
		(s.workload ~= nil) ~= (s.phases ~= nil),
		"benchmark declares a workload or phases, not both and not neither"
	)
	optFn(s.workload, "benchmark workload")
	assert(type(s.warmup) == "number" and s.warmup >= 0 and s.warmup % 1 == 0, "warmup must be a whole count")
	assert(s.warmupScope == nil or WSCOPES[s.warmupScope], "warmupScope must be workload or sample")
	posInt(s.samples, 0, "samples")
	if s.iterations ~= nil then
		posInt(s.iterations, 0, "iterations")
	end
	if s.percentiles ~= nil then
		Performance.summarize {
			samples = {},
			unit = s.unit,
			context = { environment = "check", signal = "check", timing = "observed" },
			percentiles = s.percentiles,
		}
	end
	checkBudget(s.budget, "")
	assert(
		type(s.environment) == "table" and hasText(s.environment.observed),
		"benchmark must name the observed environment identity"
	)
	optNonneg(s.maxSpread, "maxSpread")
	posFin(s.deadlineSeconds, "deadlineSeconds")
	if s.yardstick ~= nil then
		checkYardstick(s.yardstick)
	end
	optFn(s.setup, "setup")
	optFn(s.teardown, "teardown")
	optFn(s.beforeSample, "beforeSample")
	optFn(s.afterSample, "afterSample")
	optFn(s.finalize, "finalize")
	optFn(s.judge, "judge")
	assert(s.finalize == nil or s.iterations == nil or s.iterations == 1, "finalize needs one iteration per sample")
	if s.heap ~= nil then
		assert(type(s.heap.probe) == "function", "heap needs a probe function")
		assert(type(s.heap.unit) == "string" and s.heap.unit ~= "", "heap needs a unit")
		optNonneg(s.heap.maximumGrowth, "heap.maximumGrowth")
	end
	if s.host ~= nil then
		assert(type(s.host.load) == "function", "host needs a load function")
		posFin(s.host.maximumLoadPerCore, "host.maximumLoadPerCore")
	end
	local hasY = s.yardstick ~= nil or owned == true
	checkBaseline(s.baseline, hasY, "")
	local phases = s.phases
	if phases == nil then
		return
	end
	assert(type(phases) == "table" and #phases > 0, "phases must be a nonempty array")
	local noTop = s.budget == nil
		and s.baseline == nil
		and s.judge == nil
		and s.maxSpread == nil
		and s.finalize == nil
		and s.iterations == nil
	assert(
		noTop,
		"a benchmark with phases declares budget, baseline, judge and maxSpread on each phase, and declares no finalize or iterations"
	)
	assert(
		s.warmup == 0 or s.beforeSample == nil or s.warmupScope == "sample",
		"phases with a beforeSample need warmupScope sample"
	)
	local names: { [string]: boolean } = {}
	for i, p in phases do
		assert(type(i) == "number" and i >= 1 and i <= #phases, "phases must be a dense array")
		assert(hasText(p.name), "a phase needs a name")
		assert(not names[p.name], ("phase %q is declared twice"):format(p.name))
		names[p.name] = true
		assert(type(p.run) == "function", ("phase %q needs a run function"):format(p.name))
		local lbl = ("phase %q: "):format(p.name)
		checkBudget(p.budget, lbl)
		checkBaseline(p.baseline, hasY, lbl)
		optNonneg(p.maxSpread, lbl .. "maxSpread")
		optFn(p.judge, lbl .. "judge")
	end
end

local function checkCollection(c: Collection)
	local n = c.calibrationAttempts
	assert(
		n == nil or (n % 1 == 0 and n >= 1 and n <= 4),
		"collection.calibrationAttempts must be an integer from one to four"
	)
	assert(hasText(c.name), "collection needs a name")
	assert(#c.benchmarks > 0, "collection needs at least one benchmark")
	checkYardstick(c.yardstick)
	local unit = c.benchmarks[1].unit
	for _, m in c.benchmarks do
		check(m, true)
		assert(m.yardstick == nil, "a collection owns the yardstick; a member declares none")
		assert(m.unit == unit, "every member of a collection shares one unit")
	end
end

return { check = check, checkCollection = checkCollection }
