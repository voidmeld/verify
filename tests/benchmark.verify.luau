--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Benchmark = require "../src/benchmark"
local Verify = require "../src/core"
local Gate = require "../src/gate"

type Timeline = { now: number, calls: number }

type Extra = {
	maxSpread: number?,
	environment: { observed: string, accepted: { string }? }?,
	baseline: Benchmark.Baseline?,
	acceptedBaselines: { string }?,
	yardstick: Benchmark.Yardstick?,
	deadlineSeconds: number?,
	budget: { p50: number?, p95: number?, p99: number?, maximum: number? }?,
}

local function timeline(): Timeline
	return { now = 0, calls = 0 }
end

local function frozen(): number
	return 0
end

local function spec(line: Timeline, durations: { number }, extra: Extra?): Benchmark.Spec
	local more: Extra = extra or {}
	local index = 0
	local result: Benchmark.Spec = {
		name = "workload",
		unit = "milliseconds",
		warmup = 2,
		samples = #durations,
		workload = function()
			line.calls += 1
			if line.calls > 2 then
				index += 1
				line.now += durations[(index - 1) % #durations + 1] / 1000
			end
		end,
		budget = more.budget or { p95 = 10 },
		environment = more.environment or { observed = "lab-a", accepted = { "lab-a" } },
		clock = function()
			return line.now
		end,
		maxSpread = more.maxSpread,
		baseline = more.baseline,
		acceptedBaselines = more.acceptedBaselines,
		yardstick = more.yardstick,
		deadlineSeconds = more.deadlineSeconds,
	}
	return result
end

local function execute(benchmark: Benchmark.Spec): Verify.Report
	local harness = Verify.createHarness { now = frozen }
	harness:case("bench", Benchmark.case(benchmark))
	return harness:run { executor = "bench-test" }
end

local function rounded(values: { number }): { number }
	local result: { number } = {}
	for _, value in values do
		table.insert(result, math.floor(value * 1000 + 0.5) / 1000)
	end
	return result
end

local function steady(): { number }
	return { 2, 2, 2, 2, 2, 2, 2, 2 }
end

local function reasonsOf(issues: { Benchmark.Invalid }): { string }
	local out: { string } = {}
	for _, issue in issues do
		table.insert(out, issue.reason)
	end
	return out
end

local function makeBaseline(value: number?, tolerance: number?, yardstick: number?, env: string?): Benchmark.Baseline
	return {
		identity = "run-7",
		environment = env or "lab-a",
		unit = "milliseconds",
		metric = "p50",
		value = value,
		tolerance = tolerance or 0.25,
		yardstick = yardstick,
	}
end

describe("benchmark execution", function()
	it("measures real and virtual workloads, checks budgets, spread and environment acceptance", function()
		local total = 0
		local real = execute {
			name = "sum",
			unit = "milliseconds",
			warmup = 2,
			samples = 5,
			iterations = 50,
			workload = function()
				for value = 1, 200 do
					total += value
				end
			end,
			budget = { maximum = 5000 },
			environment = { observed = "any" },
		}
		local m = assert(real.results[1].evidence).measurements[1]
		assert(
			real.results[1].status == "passed"
				and #m.input.samples == 5
				and m.input.unit == "milliseconds"
				and m.evaluation.status == "passed"
				and total > 0
		)

		local line = timeline()
		local res = Benchmark.run(spec(line, steady()))
		assert(line.calls == 10 and res.warmupRuns == 2 and #res.invalid == 0)
		expect(rounded(res.samples)):toEqual(steady())
		expect(res.summary.p50):toBeCloseTo(2, 1e-9)

		expect(execute(spec(timeline(), steady())).results[1].status):toEqual "passed"
		local over = execute(spec(timeline(), { 20, 20, 20, 20 })).results[1]
		local overM = assert(over.evidence).measurements[1]
		assert(over.status == "failed" and overM.evaluation.reason == "limit_exceeded")
		expect(rounded(overM.input.samples)):toEqual { 20, 20, 20, 20 }

		local uLine = timeline()
		local unstable = execute(spec(uLine, { 1, 1, 1, 1, 1, 1, 9, 9 }, { maxSpread = 0.5 })).results[1]
		assert(unstable.status == "unsupported" and uLine.calls == 10)
		expect(unstable.missingCapabilities):toEqual { "measurement:unstable" }
		expect(rounded(assert(unstable.evidence).measurements[1].input.samples)):toEqual { 1, 1, 1, 1, 1, 1, 9, 9 }

		local eLine = timeline()
		local mismatch = execute(
			spec(eLine, steady(), { environment = { observed = "ci-shared", accepted = { "lab-a" } } })
		).results[1]
		assert(mismatch.status == "unsupported" and eLine.calls == 0)
		expect(mismatch.missingCapabilities):toEqual { "measurement:environment_mismatch" }
	end)

	it("validates baseline identity, environment, unit and detects regressions", function()
		local base = makeBaseline(2, 0.1)
		local wrongId = Benchmark.run(spec(timeline(), steady(), { baseline = base, acceptedBaselines = { "run-9" } }))
		assert(wrongId.invalid[1].reason == "baseline_mismatch" and #wrongId.samples == 0)

		local elsewhere = table.clone(base)
		elsewhere.environment = "laptop"
		local wrongEnv = execute(spec(timeline(), steady(), { baseline = elsewhere })).results[1]
		expect(wrongEnv.status):toEqual "unsupported"
		expect(wrongEnv.missingCapabilities):toEqual { "measurement:baseline_mismatch" }

		local otherUnit = table.clone(base)
		otherUnit.unit = "seconds"
		expect(Benchmark.run(spec(timeline(), steady(), { baseline = otherUnit })).invalid[1].detail):toContain "unit"

		local match = makeBaseline(2, 0.25)
		expect(
			execute(spec(timeline(), steady(), { baseline = match, acceptedBaselines = { "run-7" } })).results[1].status
		):toEqual "passed"
		local slow = execute(
			spec(timeline(), { 4, 4, 4, 4, 4, 4, 4, 4 }, { baseline = match, acceptedBaselines = { "run-7" } })
		).results[1]
		expect(slow.status):toEqual "failed"
		expect(slow.failures[1].message):toContain "exceeds the baseline"
		local comp =
			assert(Benchmark.run(spec(timeline(), { 4, 4, 4, 4, 4, 4, 4, 4 }, { baseline = match })).comparison)
		expect(comp.regressed):toEqual(true)
		expect(comp.limit):toBeCloseTo(2.5, 1e-9)
	end)

	local function retrySpec(
		durations: { number },
		samples: number?,
		maxSpread: number?,
		maxDrift: number?
	): Benchmark.Spec
		local line, calls = timeline(), 0
		return spec(line, steady(), {
			yardstick = {
				run = function()
					calls += 1
					line.now += durations[(calls - 1) % #durations + 1] / 1000
				end,
				samples = samples or 1,
				maxSpread = maxSpread or 0.5,
				maxDrift = maxDrift or 0.2,
			},
		})
	end

	it("retries drifted timings up to 3 attempts while keeping failures, budgets and deadlines", function()
		local benchmark = retrySpec { 1, 3, 2, 2 }
		local setups, teardowns, judgments = 0, 0, 0
		benchmark.setup = function()
			setups += 1
		end
		benchmark.teardown = function()
			teardowns += 1
		end
		benchmark.judge = function()
			judgments += 1
			return nil
		end
		local res = Benchmark.run(benchmark)
		assert(
			res.attempts == 2
				and #res.invalid == 0
				and res.failure == nil
				and setups == 1
				and teardowns == 1
				and judgments == 1
		)
		expect(rounded(res.samples)):toEqual(steady())
		expect(rounded(res.yardstickBefore)):toEqual { 2 }
		expect(rounded(res.yardstickAfter)):toEqual { 2 }
		local measured = retrySpec { 1, 3, 2, 2 }
		measured.budget = nil
		local mRep = execute(measured).results[1]
		assert(mRep.status == "passed" and mRep.steps[1].name == "benchmark workload attempts: 2")
		expect(assert(mRep.evidence).measurements[1].evaluation.reason):toEqual "measured"

		local drifted = Benchmark.run(retrySpec { 1, 3 })
		assert(drifted.attempts == 3 and drifted.failure == nil)
		expect(reasonsOf(drifted.invalid)):toContain "yardstick_drift"
		local dRep = execute(retrySpec { 1, 3 }).results[1]
		assert(dRep.status == "unsupported" and dRep.steps[1].name == "benchmark workload attempts: 3")
		expect(dRep.missingCapabilities):toContain "measurement:yardstick_drift"

		local clean = Benchmark.run(retrySpec { 1, 1 })
		assert(clean.attempts == 1 and #clean.invalid == 0 and clean.failure == nil)
		local cRep = execute(retrySpec { 1, 1 }).results[1]
		assert(cRep.status == "passed" and cRep.steps[1].name == "benchmark workload attempts: 1")

		local broken = retrySpec { 1, 3 }
		broken.workload = function(): ()
			error "broken workload"
		end
		expect(Benchmark.run(broken).attempts):toEqual(1)

		local slow = retrySpec { 1, 1 }
		slow.budget = { p95 = 1 }
		assert(Benchmark.run(slow).attempts == 1 and execute(slow).results[1].status == "failed")
		local retriedSlow = retrySpec { 1, 3, 2, 2 }
		retriedSlow.budget = { p95 = 1 }
		expect(execute(retriedSlow).results[1].status):toEqual "failed"

		local limited = retrySpec { 1, 3 }
		limited.deadlineSeconds = 0.025
		local limRes = Benchmark.run(limited)
		assert(
			limRes.attempts == 2
				and limRes.invalid[1].reason == "deadline_exceeded"
				and #limRes.samples < limited.samples
		)
	end)

	it("detects yardstick drift across statistics, bases and batched yardsticks", function()
		local multi = Benchmark.run(retrySpec({ 1, 1, 1, 3, 3, 3 }, 3, 0.5, 0.2))
		expect(reasonsOf(multi.invalid)):toContain "yardstick_drift"
		expect(rounded(multi.yardstickBefore)):toEqual { 1, 1, 1 }
		expect(rounded(multi.yardstickAfter)):toEqual { 3, 3, 3 }
		expect(#multi.samples):toEqual(8)

		local function drifted(statistic: Benchmark.YardstickStatistic?, base: Benchmark.DriftBase?): boolean
			local s = retrySpec({ 1, 1, 1, 2, 1, 1, 1, 3 }, 4, 5, 0.45)
			assert(s.yardstick).driftStatistic, assert(s.yardstick).driftBase = statistic, base
			return table.find(reasonsOf(Benchmark.run(s).invalid), "yardstick_drift") ~= nil
		end
		assert(
			not drifted(nil, nil)
				and not drifted("median", "mean")
				and drifted("p95", nil)
				and drifted("p95", "first")
				and not drifted("p95", "mean")
		)

		local bLine, bCalls = timeline(), 0
		local batched = Benchmark.collect {
			name = "batched",
			clock = function()
				return bLine.now
			end,
			benchmarks = { spec(bLine, steady()) },
			yardstick = {
				run = function()
					bCalls += 1
					bLine.now += if bCalls <= 6 or (bCalls > 18 and bCalls <= 24) then 0.100 else 0.002
				end,
				samples = 4,
				iterations = 3,
				warmup = 2,
				maxSpread = 0.1,
				maxDrift = 0.15,
			},
		}
		assert(bCalls == 36 and #batched.invalid == 0)
		expect(rounded(batched.yardstickBefore)):toEqual { 2, 2, 2, 2 }
		expect(rounded(batched.yardstickAfter)):toEqual { 2, 2, 2, 2 }

		local dLine, dCalls = timeline(), 0
		local tool: Benchmark.Yardstick = {
			run = function()
				dCalls += 1
				dLine.now += if (dCalls - 1) % 16 < 8 then 0.001 else 0.002
			end,
			samples = 4,
			iterations = 2,
			maxSpread = 100,
			maxDrift = 0.15,
		}
		expect(Benchmark.run(spec(dLine, steady(), { yardstick = tool })).invalid[1].reason):toBe "yardstick_drift"
		tool.warmup = 1
		tool.run = function(): ()
			error "warmup failed"
		end
		expect(assert(Benchmark.run(spec(dLine, steady(), { yardstick = tool })).failure)):toContain "warmup failed"
		for _, bad in { 0, -1, 1.5, math.huge } do
			tool.iterations = bad
			expect(function()
				Benchmark.run(spec(dLine, steady(), { yardstick = tool }))
			end):toThrow "yardstick.iterations"
		end
		tool.iterations = 1
		for _, bad in { -1, 1.5, math.huge } do
			tool.warmup = bad
			expect(function()
				Benchmark.run(spec(dLine, steady(), { yardstick = tool }))
			end):toThrow "yardstick.warmup"
		end
	end)

	it("handles deadlines, raising workloads, backwards clocks and malformed specs", function()
		local dl =
			execute(spec(timeline(), { 600, 600, 600, 600 }, { deadlineSeconds = 1, budget = { p95 = 2000 } })).results[1]
		assert(dl.status == "unsupported" and #assert(dl.evidence).measurements[1].input.samples < 4)
		expect(table.find(dl.missingCapabilities, "measurement:deadline_exceeded")):toBeTruthy()

		local raising = execute({
			name = "raises",
			unit = "milliseconds",
			warmup = 0,
			samples = 3,
			workload = function()
				error "workload broke"
			end,
			budget = { p95 = 5 },
			environment = { observed = "any" },
		}).results[1]
		expect(raising.status):toEqual "failed"
		expect(raising.failures[1].message):toContain "workload broke"

		local ticks, pos = { 5, 5, 3, 3 }, 0
		expect(Benchmark.run({
			name = "backwards",
			unit = "milliseconds",
			warmup = 0,
			samples = 1,
			workload = function() end,
			budget = { p95 = 5 },
			environment = { observed = "any" },
			clock = function()
				pos += 1
				return ticks[math.min(pos, #ticks)]
			end,
		}).failure):toContain "invalid"

		local base = spec(timeline(), steady())
		local noSamples = table.clone(base)
		noSamples.samples = 0
		expect(function()
			Benchmark.run(noSamples)
		end):toThrow "samples"
		local noEnv = table.clone(base)
		noEnv.environment = { observed = " " }
		expect(function()
			Benchmark.run(noEnv)
		end):toThrow "environment"
	end)
end)

describe("benchmark measurement without a budget", function()
	it("measures without a budget, reports measured-only and compares to a recorded baseline", function()
		local unbudgeted = spec(timeline(), steady())
		unbudgeted.budget = nil
		local report = execute(unbudgeted)
		local r = report.results[1]
		local m = assert(r.evidence).measurements[1]
		assert(
			r.status == "passed"
				and m.evaluation.reason == "measured"
				and Verify.decode(report).results[1].evidence ~= nil
		)
		expect(r.limitations):toEqual { "measured only: no budget declared" }
		expect(m.evaluation.summary.total):toBeCloseTo(16, 1e-9)
		expect(m.evaluation.summary.deviation):toBeCloseTo(0, 1e-9)

		local recorded = makeBaseline(nil, 0.25)
		recorded.samples = { 2, 2, 2, 2 }
		local good = assert(Benchmark.run(spec(timeline(), steady(), { baseline = recorded })).comparison)
		expect(good.baseline):toBeCloseTo(2, 1e-9)
		expect(good.regressed):toEqual(false)
		expect(
			assert(Benchmark.run(spec(timeline(), { 4, 4, 4, 4, 4, 4, 4, 4 }, { baseline = recorded })).comparison).regressed
		):toEqual(true)

		local both = table.clone(recorded)
		both.value = 2
		expect(function()
			Benchmark.run(spec(timeline(), steady(), { baseline = both }))
		end):toThrow "either a value or recorded samples"
		expect(Benchmark.run(spec(timeline(), { 1, 3, 1, 3, 1, 3, 1, 3 })).summary.deviation):toBeCloseTo(1, 1e-9)
	end)
end)

describe("benchmark collections, normalization, judgment, hooks and heap", function()
	local function member(line: Timeline, name: string, milliseconds: number): Benchmark.Spec
		return {
			name = name,
			unit = "milliseconds",
			warmup = 0,
			samples = 4,
			workload = function()
				line.now += milliseconds / 1000
			end,
			budget = { p95 = 10 },
			environment = { observed = "lab-a" },
		}
	end

	local function collection(yardsticks: { number }, maxDrift: number, attempts: number?): Benchmark.Collection
		local line, calls = timeline(), 0
		return {
			name = "suite-of-two",
			calibrationAttempts = attempts,
			yardstick = {
				run = function()
					calls += 1
					line.now += yardsticks[calls] / 1000
				end,
				samples = 2,
				maxSpread = 5,
				maxDrift = maxDrift,
			},
			benchmarks = { member(line, "first", 2), member(line, "second", 3) },
			clock = function()
				return line.now
			end,
		}
	end

	local function executeCollection(options: Benchmark.Collection): Verify.Report
		local harness = Verify.createHarness { now = frozen }
		harness:case("group", Benchmark.collection(options))
		return harness:run { executor = "bench-test" }
	end

	it("checks collection yardstick, retries invalid calibration, validates bounds and binds gate digest", function()
		local passed = executeCollection(collection({ 1, 1, 1, 1 }, 0.2)).results[1]
		assert(passed.status == "passed" and #assert(passed.evidence).measurements == 2)

		local drifted = executeCollection(collection({ 1, 1, 3, 3 }, 0.2)).results[1]
		assert(drifted.status == "unsupported" and #assert(drifted.evidence).measurements == 2)
		expect(drifted.missingCapabilities):toEqual { "measurement:yardstick_drift" }
		local raw = Benchmark.collect(collection({ 1, 1, 3, 3 }, 0.2))
		assert(#raw.results == 2 and raw.attempts == nil)
		expect(rounded(raw.yardstickBefore)):toEqual { 1, 1 }
		expect(rounded(raw.yardstickAfter)):toEqual { 3, 3 }

		local group, cleaned = collection({ 1, 1, 3, 3, 1, 1, 1, 1 }, 0.2, 2), 0
		group.benchmarks[1].afterSample = function()
			cleaned += 1
		end
		local retried = Benchmark.collect(group)
		local attempts = assert(retried.attempts)
		assert(
			#attempts == 2
				and #attempts[1].invalid == 1
				and #attempts[2].invalid == 0
				and #retried.invalid == 0
				and cleaned == 8
		)
		expect(rounded(attempts[1].yardstickAfter)):toEqual { 3, 3 }
		expect(rounded(attempts[1].results[1].samples)):toEqual { 2, 2, 2, 2 }

		local rep = executeCollection(collection({ 1, 1, 3, 3, 1, 1, 1, 1 }, 0.2, 2)).results[1]
		local art = rep.artifacts[1]
		assert(rep.status == "passed" and art.name == "calibration-attempts.tsv")
		expect(assert(art.content)):toContain "attempt\t1"
		expect(assert(art.content)):toContain "attempt\t2"
		expect(assert(art.content)):toContain "yardstick_drift"

		local three = Benchmark.collect(collection({ 1, 1, 3, 3, 1, 1, 3, 3, 1, 1, 1, 1 }, 0.2, 3))
		assert(#assert(three.attempts) == 3 and #assert(three.attempts)[2].invalid == 1 and #three.invalid == 0)
		expect(#assert(Benchmark.collect(collection({ 1, 1, 3, 3, 1, 1, 3, 3, 1, 1, 3, 3 }, 0.2, 3)).attempts)):toEqual(
			3
		)

		local function digest(n: number?): string
			return Gate.define({
				id = "calibration-policy",
				producers = {
					{ id = "benchmark", kind = "benchmark", collection = collection({ 1, 1, 1, 1 }, 0.2, n) },
				},
			}).digest
		end
		assert(digest(nil) == digest(1) and digest(1) ~= digest(2) and digest(2) ~= digest(3))

		local stillBad = executeCollection(collection({ 1, 1, 3, 3, 1, 1, 3, 3 }, 0.2, 2)).results[1]
		assert(stillBad.status == "unsupported" and #stillBad.artifacts == 1)
		for _, bad in { 0, 5, 1.5, math.huge, math.nan } do
			expect(function()
				Benchmark.collect(collection({ 1, 1, 1, 1 }, 0.2, bad))
			end):toThrow "calibrationAttempts"
		end

		local calls, broken = 0, collection({ 1, 1, 3, 3 }, 0.2, 2)
		broken.benchmarks[1].workload = function(): ()
			calls += 1
			error "workload failed"
		end
		local failed = Benchmark.collect(broken)
		assert(#assert(failed.attempts) == 1 and failed.results[1].failure ~= nil and calls == 1)
		local slow = collection({ 1, 1, 1, 1 }, 0.2, 2)
		slow.benchmarks[1].budget = { p95 = 1 }
		expect(#assert(Benchmark.collect(slow).attempts)):toEqual(1)
		local judged = collection({ 1, 1, 1, 1 }, 0.2, 2)
		judged.benchmarks[1].budget = { p95 = 1 }
		expect(executeCollection(judged).results[1].status):toEqual "failed"
	end)

	it("supplies collection yardstick to judges and baselines, and validates collection structure", function()
		local order: { string }, seen: Benchmark.Judgment? = {}, nil
		local group = collection({ 1, 1, 2, 2 }, 5)
		group.benchmarks[1].baseline = makeBaseline(4, 0.25, 2, "laptop")
		group.benchmarks[2].baseline = makeBaseline(1, 0.25, 2, "laptop")
		group.benchmarks[1].judge = function(view)
			seen = view
			table.insert(order, "judge")
			return nil
		end
		local raw = Benchmark.collect(group)
		table.insert(order, "collected")
		expect(order):toEqual { "judge", "collected" }
		local view = assert(seen)
		expect(rounded(view.yardstickBefore)):toEqual { 1, 1 }
		expect(rounded(view.yardstickAfter)):toEqual { 2, 2 }
		expect(assert(view.yardstickBeforeSummary.p50)):toBeCloseTo(1, 1e-9)
		expect(assert(view.yardstickAfterSummary.p50)):toBeCloseTo(2, 1e-9)
		expect(#view.samples):toEqual(4)
		local c1, c2 = assert(raw.results[1].comparison), assert(raw.results[2].comparison)
		assert(c1.normalized and not c1.regressed and c2.regressed)
		expect(c1.observed):toBeCloseTo(2, 1e-9)
		expect(executeCollection(collection({ 1, 1, 1, 1 }, 5)).results[1].status):toEqual "passed"

		local judged, drifting = 0, collection({ 1, 1, 3, 3 }, 0.2)
		drifting.benchmarks[1].judge = function()
			judged += 1
			return nil
		end
		assert(executeCollection(drifting).results[1].status == "unsupported" and judged == 0)

		local refusing = collection({ 1, 1, 1, 1 }, 5)
		refusing.benchmarks[2].judge = function(v)
			assert(type(v.yardstickAfter) == "table")
			return if #v.yardstickAfter == 2 then "own rule refused" else nil
		end
		local refused = executeCollection(refusing).results[1]
		expect(refused.status):toEqual "failed"
		expect(refused.failures[1].message):toContain "own rule refused"

		local owned = collection({ 1, 1, 1, 1 }, 0.2)
		owned.benchmarks[1].yardstick = owned.yardstick
		expect(function()
			Benchmark.collect(owned)
		end):toThrow "owns the yardstick"
		local empty = collection({ 1, 1, 1, 1 }, 0.2)
		empty.benchmarks = {}
		expect(function()
			Benchmark.collect(empty)
		end):toThrow "at least one benchmark"
	end)

	it("normalizes cross-machine baselines by yardstick statistic and honors floors", function()
		local function measured(ms: number, readings: { number }, baseYardstick: number?): Benchmark.Spec
			local line, pos = timeline(), 0
			local result = member(line, "scaled", ms)
			result.clock = function()
				return line.now
			end
			result.yardstick = {
				run = function()
					pos += 1
					line.now += readings[(pos - 1) % #readings + 1] / 1000
				end,
				samples = #readings,
				maxSpread = 100,
				maxDrift = 100,
			}
			result.baseline = makeBaseline(2, 0.25, baseYardstick or 1, "laptop")
			return result
		end

		local slower = Benchmark.run(measured(4, { 2, 2 }, 1))
		local held = assert(slower.comparison)
		assert(#slower.invalid == 0 and held.normalized and not held.regressed)
		expect(held.observed):toBeCloseTo(2, 1e-9)

		local regressed = execute(measured(8, { 2, 2 }, 1)).results[1]
		expect(regressed.status):toEqual "failed"
		expect(regressed.failures[1].message):toContain "yardstick-normalized baseline"

		local unnorm = measured(4, { 2, 2 }, 1)
		assert(unnorm.baseline).yardstick = nil
		expect(Benchmark.run(unnorm).invalid[1].reason):toEqual "baseline_mismatch"
		local lacking = measured(4, { 2, 2 }, 1)
		lacking.yardstick = nil
		expect(function()
			Benchmark.run(lacking)
		end):toThrow "declare a yardstick"

		local byMedian = assert(Benchmark.run(measured(10, { 1, 1, 1, 5 })).comparison)
		expect(byMedian.observed):toBeCloseTo(10, 1e-9)
		expect(byMedian.regressed):toEqual(true)
		local byTail = measured(10, { 1, 1, 1, 5 })
		assert(byTail.baseline).yardstickStatistic = "p95"
		local tail = assert(Benchmark.run(byTail).comparison)
		expect(tail.observed):toBeCloseTo(2, 1e-9)
		assert(not tail.regressed and not tail.floored)

		local quiet = measured(8, { 1, 1 })
		assert(quiet.baseline).floor = { limit = 10 }
		local qComp = assert(Benchmark.run(quiet).comparison)
		assert(qComp.observed > qComp.limit and qComp.floored and not qComp.regressed)

		local loud = measured(8, { 1, 1 })
		assert(loud.baseline).floor = { limit = 5 }
		local lComp = assert(Benchmark.run(loud).comparison)
		assert(not lComp.floored and lComp.regressed)

		local rec = measured(8, { 1, 1 })
		assert(rec.baseline).floor = { limit = 10, metric = "p95", recorded = 12 }
		expect(assert(Benchmark.run(rec).comparison).regressed):toEqual(true)

		local undeclared = measured(8, { 1, 1 })
		assert(undeclared.baseline).floor = { limit = 10, metric = "p95" }
		expect(function()
			Benchmark.run(undeclared)
		end):toThrow "baseline.floor needs recorded"

		local orphan = measured(8, { 1, 1 })
		assert(orphan.baseline).yardstick = nil
		assert(orphan.baseline).yardstickStatistic = "p95"
		expect(function()
			Benchmark.run(orphan)
		end):toThrow "yardstickStatistic needs baseline.yardstick"
	end)

	it("applies judges, untimed hooks, teardown on failure and heap probes", function()
		local function judged(judge: (view: Benchmark.Judgment) -> string?): Benchmark.Spec
			local s = spec(timeline(), { 1, 1, 1, 9 })
			s.judge = judge
			return s
		end
		local seen = 0
		expect(execute(judged(function(v)
			seen = #v.samples
			return nil
		end)).results[1].status):toEqual "passed"
		expect(seen):toEqual(4)
		local refused = execute(judged(function(v)
			local peak = 0
			for _, sample in v.samples do
				peak = math.max(peak, sample)
			end
			return if peak > 5 then ("a sample reached %g"):format(peak) else nil
		end)).results[1]
		expect(refused.status):toEqual "failed"
		expect(refused.failures[1].message):toContain "refused by its judge: a sample reached 9"
		local raising = execute(judged(function()
			error "judge broke"
		end)).results[1]
		expect(raising.status):toEqual "failed"
		expect(raising.failures[1].message):toContain "judge raised"
		local skipped, unstable = 0, spec(timeline(), { 1, 1, 1, 1, 1, 1, 9, 9 }, { maxSpread = 0.5 })
		unstable.judge = function()
			skipped += 1
			return nil
		end
		assert(execute(unstable).results[1].status == "unsupported" and skipped == 0)

		local hLine, order: { string } = timeline(), {}
		local hooked = spec(hLine, { 2, 2, 2 })
		hooked.warmup = 0
		hooked.setup = function()
			table.insert(order, "setup")
			hLine.now += 100
		end
		hooked.beforeSample = function()
			table.insert(order, "before")
			hLine.now += 50
		end
		hooked.afterSample = function()
			table.insert(order, "after")
			hLine.now += 50
		end
		hooked.teardown = function()
			table.insert(order, "teardown")
		end
		local hRes = Benchmark.run(hooked)
		expect(order):toEqual { "setup", "before", "after", "before", "after", "before", "after", "teardown" }
		expect(#hRes.samples):toEqual(3)
		expect(hRes.summary.maximum):toBeLessThan(1e6)

		local torn, ran = 0, 0
		local badWork = spec(timeline(), { 1, 1 })
		badWork.workload = function(): ()
			error "workload broke"
		end
		badWork.teardown = function()
			torn += 1
		end
		expect(Benchmark.run(badWork).failure):toContain "workload broke"
		expect(torn):toEqual(1)

		local badSetup = spec(timeline(), { 1, 1 })
		badSetup.setup = function(): ()
			error "scene missing"
		end
		badSetup.workload = function()
			ran += 1
		end
		badSetup.teardown = function()
			torn += 1
		end
		local bsRes = execute(badSetup).results[1]
		assert(bsRes.status == "failed" and ran == 0 and torn == 2)
		expect(bsRes.failures[1].message):toContain "setup raised: "

		local badTear = spec(timeline(), { 1, 1 })
		badTear.teardown = function(): ()
			error "scene stuck"
		end
		expect(Benchmark.run(badTear).failure):toContain "teardown raised"

		local function withHeap(readings: { number? }, limit: number?): Benchmark.Spec
			local pos, s = 0, spec(timeline(), { 1, 1, 1, 1 })
			s.heap = {
				unit = "kilobytes",
				maximumGrowth = limit,
				probe = function(): number?
					pos += 1
					return readings[pos]
				end,
			}
			return s
		end
		expect(Benchmark.run(withHeap({ 100, 120 }, 50)).heap):toEqual {
			before = 100,
			after = 120,
			growth = 20,
			unit = "kilobytes",
		}
		expect(execute(withHeap({ 100, 120 }, 50)).results[1].status):toEqual "passed"
		local grew = execute(withHeap({ 100, 400 }, 50)).results[1]
		expect(grew.status):toEqual "failed"
		expect(grew.failures[1].message):toContain "heap grew 300 kilobytes"
		local unsup = execute(withHeap({}, nil)).results[1]
		expect(unsup.status):toEqual "unsupported"
		expect(unsup.missingCapabilities):toEqual { "measurement:heap_unsupported" }
		expect(execute(withHeap({ 100 }, nil)).results[1].missingCapabilities):toEqual { "measurement:heap_unsupported" }
	end)
end)

return nil
