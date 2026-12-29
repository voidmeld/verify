--!strict

local Test = require "./harness"
local Brief = require "./brief"
local throws, rounded = Brief.throws, Brief.rounded
local describe, it, expect = Test.describe, Test.it, Test.expect
local Benchmark = require "../src/benchmark"
local Verify = require "../src/core"
local Gate = require "../src/gate"
local Kit = require "./lib/benchmark-fixture"
type Timeline = Kit.Timeline
type Extra = Kit.Extra
local timeline, frozen, spec, execute, makeBaseline = Kit.timeline, Kit.frozen, Kit.spec, Kit.execute, Kit.makeBaseline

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
			throws("calibrationAttempts", Benchmark.collect, collection({ 1, 1, 1, 1 }, 0.2, bad))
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
		throws("owns the yardstick", Benchmark.collect, owned)
		local empty = collection({ 1, 1, 1, 1 }, 0.2)
		empty.benchmarks = {}
		throws("at least one benchmark", Benchmark.collect, empty)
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
		throws("declare a yardstick", Benchmark.run, lacking)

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
		throws("baseline.floor needs recorded", Benchmark.run, undeclared)

		local orphan = measured(8, { 1, 1 })
		assert(orphan.baseline).yardstick = nil
		assert(orphan.baseline).yardstickStatistic = "p95"
		throws("yardstickStatistic needs baseline.yardstick", Benchmark.run, orphan)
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
