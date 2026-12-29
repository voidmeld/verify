--!strict

local Test = require "./harness"
local Brief = require "./brief"
local throws, rounded = Brief.throws, Brief.rounded
local describe, it, expect = Test.describe, Test.it, Test.expect
local Benchmark = require "../src/benchmark"
local Verify = require "../src/core"
local Kit = require "./lib/benchmark-fixture"
type Timeline = Kit.Timeline
type Extra = Kit.Extra
local timeline, spec, execute, makeBaseline = Kit.timeline, Kit.spec, Kit.execute, Kit.makeBaseline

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
			throws("yardstick.iterations", Benchmark.run, spec(dLine, steady(), { yardstick = tool }))
		end
		tool.iterations = 1
		for _, bad in { -1, 1.5, math.huge } do
			tool.warmup = bad
			throws("yardstick.warmup", Benchmark.run, spec(dLine, steady(), { yardstick = tool }))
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
		throws("samples", Benchmark.run, noSamples)
		local noEnv = table.clone(base)
		noEnv.environment = { observed = " " }
		throws("environment", Benchmark.run, noEnv)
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
		throws("either a value or recorded samples", Benchmark.run, spec(timeline(), steady(), { baseline = both }))
		expect(Benchmark.run(spec(timeline(), { 1, 3, 1, 3, 1, 3, 1, 3 })).summary.deviation):toBeCloseTo(1, 1e-9)
	end)
end)

return nil
