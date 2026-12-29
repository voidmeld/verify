--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, rounded = Brief.constant, Brief.rounded
local describe, it, expect = Test.describe, Test.it, Test.expect
local Benchmark = require "../src/benchmark"
local Verify = require "../src/core"
local Kit = require "./lib/phases-fixture"
type Timeline = Kit.Timeline
local timeline, clockOf, advance, execute, failsWith, phased =
	Kit.timeline, Kit.clockOf, Kit.advance, Kit.execute, Kit.failsWith, Kit.phased

describe("benchmark sample lifecycle", function()
	it("warms up the workload only by default and the whole sample on request", function()
		local log: { string } = {}
		local function lifecycle(scope: Benchmark.WarmupScope?): Benchmark.Spec
			return {
				name = "lifecycle",
				unit = "milliseconds",
				warmup = 2,
				warmupScope = scope,
				samples = 3,
				environment = { observed = "lab" },
				beforeSample = function()
					table.insert(log, "before")
					return nil
				end,
				workload = function()
					table.insert(log, "work")
				end,
				afterSample = function()
					table.insert(log, "after")
				end,
			}
		end
		Benchmark.run(lifecycle(nil))
		expect(table.concat(log, " ")):toEqual "work work before work after before work after before work after"
		table.clear(log)
		Benchmark.run(lifecycle "sample")
		expect(#log):toEqual(15)
		expect(table.concat(log, " ", 1, 6)):toEqual "before work after before work after"
	end)

	it("hands the per-sample state to the workload, finalize and release", function()
		local seen: { string } = {}
		local counter = 0
		Benchmark.run {
			name = "state",
			unit = "milliseconds",
			warmup = 1,
			warmupScope = "sample",
			samples = 2,
			environment = { observed = "lab" },
			beforeSample = function()
				counter += 1
				return counter
			end,
			workload = function(state)
				table.insert(seen, "work" .. tostring(state))
			end,
			finalize = function(state)
				table.insert(seen, "drain" .. tostring(state))
			end,
			afterSample = function(state)
				table.insert(seen, "free" .. tostring(state))
			end,
		}
		expect(seen):toEqual { "work1", "drain1", "free1", "work2", "drain2", "free2", "work3", "drain3", "free3" }
	end)

	it("fails when a warmup sample cannot be prepared and still releases a failed sample", function()
		local released = 0
		local broken = Benchmark.run {
			name = "broken warmup",
			unit = "milliseconds",
			warmup = 1,
			warmupScope = "sample",
			samples = 1,
			environment = { observed = "lab" },
			beforeSample = function()
				error "no environment"
			end,
			workload = function() end,
		}
		expect(broken.failure):toContain "no environment"
		expect(#broken.samples):toEqual(0)
		local failing = Benchmark.run {
			name = "failing sample",
			unit = "milliseconds",
			warmup = 0,
			samples = 1,
			environment = { observed = "lab" },
			beforeSample = function()
				return nil
			end,
			workload = function()
				error "workload broke"
			end,
			afterSample = function()
				released += 1
			end,
		}
		expect(failing.failure):toContain "workload broke"
		expect(released):toEqual(1)
	end)

	it("times the finalize step inside the sample and leaves the release untimed", function()
		local line = timeline()
		local result = Benchmark.run {
			name = "drain",
			unit = "milliseconds",
			warmup = 0,
			samples = 3,
			environment = { observed = "lab" },
			clock = clockOf(line),
			workload = function()
				advance(line, 2)
			end,
			finalize = function()
				advance(line, 3)
			end,
			afterSample = function()
				advance(line, 50)
			end,
		}
		expect(rounded(result.samples)):toEqual { 5, 5, 5 }
		expect(failsWith({
			name = "drain",
			unit = "milliseconds",
			warmup = 0,
			samples = 1,
			iterations = 4,
			environment = { observed = "lab" },
			workload = function() end,
			finalize = function() end,
		}, "finalize needs one iteration")):toEqual(true)
		local raising = Benchmark.run {
			name = "drain",
			unit = "milliseconds",
			warmup = 0,
			samples = 1,
			environment = { observed = "lab" },
			workload = function() end,
			finalize = function()
				error "drain stuck"
			end,
		}
		expect(raising.failure):toContain "drain stuck"
		expect(#raising.samples):toEqual(0)
	end)
end)

describe("benchmark phases", function()
	it("measures each phase on the per-sample state and keeps raw samples per phase", function()
		local line = timeline()
		local result = Benchmark.run(phased(line, { { 4, 1 }, { 6, 1 }, { 5, 2 } }))
		expect(rounded(result.phases[1].samples)):toEqual { 4, 6, 5 }
		expect(rounded(result.phases[2].samples)):toEqual { 1, 1, 2 }
		expect(rounded(result.samples)):toEqual { 5, 7, 7 }
		expect(result.phases[1].measurement):toEqual "scenario/cold"
		expect(result.phases[1].summary.context.signal):toEqual "scenario/cold"
		expect(result.phases[2].summary.p50):toBeCloseTo(1, 1e-9)
		expect(result.warmupRuns):toEqual(1)
	end)

	it("reports one measurement per phase with its own budget in the one case", function()
		local line = timeline()
		local report = execute(phased(line, { { 4, 1 }, { 4, 1 }, { 4, 1 } }))
		expect(report.results[1].status):toEqual "passed"
		local measurements = assert(report.results[1].evidence).measurements
		expect(#measurements):toEqual(2)
		expect(measurements[1].name):toEqual "scenario/cold"
		expect(measurements[2].name):toEqual "scenario/steady"
		expect(measurements[1].limits.p95):toEqual(10)
		local over = execute(phased(timeline(), { { 40, 1 }, { 40, 1 }, { 40, 1 } }))
		expect(over.results[1].status):toEqual "failed"
		local evidence = assert(over.results[1].evidence)
		expect(evidence.measurements[1].evaluation.status):toEqual "failed"
		expect(evidence.measurements[2].evaluation.status):toEqual "passed"
	end)

	it("reports unbudgeted phases as measured only", function()
		local line = timeline()
		local spec = phased(line, { { 4, 1 }, { 4, 1 } })
		local phases = assert(spec.phases)
		phases[2].budget = nil
		local options = Benchmark.case(spec)
		expect(options.limitations):toEqual { "measured only: no budget declared for phase steady" }
	end)

	it("compares and judges each phase on its own and refuses a regression in one", function()
		local line = timeline()
		local spec = phased(line, { { 4, 1 }, { 4, 1 }, { 4, 1 } })
		local phases = assert(spec.phases)
		phases[1].baseline = {
			identity = "run-1",
			environment = "lab",
			unit = "milliseconds",
			metric = "p50",
			value = 2,
			tolerance = 0.5,
		}
		local judged: { string } = {}
		phases[2].judge = function(view)
			table.insert(judged, tostring(view.phase))
			return "steady phase looks wrong"
		end
		local result = Benchmark.run(spec)
		expect(assert(result.phases[1].comparison).regressed):toEqual(true)
		expect(result.phases[2].comparison):toBeNil()
		expect(result.phases[2].judgment):toEqual "steady phase looks wrong"
		expect(judged):toEqual { "steady" }
		local report = execute(spec)
		expect(report.results[1].status):toEqual "failed"
		local messages: { string } = {}
		for _, failure in report.results[1].failures do
			table.insert(messages, failure.message)
		end
		local joined = table.concat(messages, "\n")
		expect(joined):toContain "scenario/cold p50"
		expect(joined):toContain "scenario/steady was refused by its judge"
	end)

	it("marks an unstable phase unsupported and skips its judge", function()
		local line = timeline()
		local spec = phased(line, { { 1, 1 }, { 1, 1 }, { 9, 1 }, { 9, 1 } })
		local phases = assert(spec.phases)
		phases[1].maxSpread = 0.5
		local called = false
		phases[1].judge = function()
			called = true
			return nil
		end
		local result = Benchmark.run(spec)
		expect(result.phases[1].invalid[1].reason):toEqual "unstable"
		expect(#result.phases[2].invalid):toEqual(0)
		expect(called):toEqual(false)
		local report = execute(spec)
		expect(report.results[1].status):toEqual "unsupported"
		expect(report.results[1].missingCapabilities):toEqual { "measurement:unstable" }
	end)

	it("runs phase baselines through a collection with the shared yardstick", function()
		local line = timeline()
		local member = phased(line, { { 4, 1 }, { 4, 1 }, { 4, 1 } }, 0)
		local phases = assert(member.phases)
		phases[1].baseline = {
			identity = "run-1",
			environment = "lab",
			unit = "milliseconds",
			metric = "p50",
			value = 2,
			tolerance = 0.5,
		}
		local collection: Benchmark.Collection = {
			name = "group",
			clock = clockOf(line),
			yardstick = {
				run = function()
					advance(line, 1)
				end,
				samples = 2,
				maxSpread = 1,
				maxDrift = 1,
			},
			benchmarks = { member },
		}
		local collected = Benchmark.collect(collection)
		expect(#collected.results[1].phases):toEqual(2)
		expect(assert(collected.results[1].phases[1].comparison).regressed):toEqual(true)
		local harness = Verify.createHarness { now = constant(0) }
		harness:case("group", Benchmark.collection(collection))
		local report = harness:run { executor = "phases-test" }
		expect(report.results[1].status):toEqual "failed"
		expect(#assert(report.results[1].evidence).measurements):toEqual(2)
	end)

	it("refuses malformed phase declarations", function()
		local line = timeline()
		local both = phased(line, { { 1, 1 } })
		both.workload = function() end
		expect(failsWith(both, "workload or phases")):toEqual(true)
		local neither = phased(line, { { 1, 1 } })
		neither.phases = nil
		expect(failsWith(neither, "workload or phases")):toEqual(true)
		local duplicate = phased(line, { { 1, 1 } })
		assert(duplicate.phases)[2].name = "cold"
		expect(failsWith(duplicate, "declared twice")):toEqual(true)
		local budgeted = phased(line, { { 1, 1 } })
		budgeted.budget = { p95 = 1 }
		expect(failsWith(budgeted, "on each phase")):toEqual(true)
		local unnamed = phased(line, { { 1, 1 } })
		assert(unnamed.phases)[1].name = " "
		expect(failsWith(unnamed, "needs a name")):toEqual(true)
		local cold = phased(line, { { 1, 1 } })
		cold.warmupScope = "workload"
		expect(failsWith(cold, "warmupScope sample")):toEqual(true)
		local negative = phased(line, { { 1, 1 } })
		assert(negative.phases)[1].budget = { p95 = -1 }
		expect(failsWith(negative, "budget.p95")):toEqual(true)
		local empty = phased(line, { { 1, 1 } })
		empty.phases = {}
		expect(failsWith(empty, "nonempty")):toEqual(true)
	end)

	it("fails when a phase raises and keeps the earlier phases consistent", function()
		local line = timeline()
		local spec = phased(line, { { 1, 1 }, { 1, 1 } })
		assert(spec.phases)[2].run = function(): ()
			error "second phase broke"
		end
		local result = Benchmark.run(spec)
		expect(result.failure):toContain "second phase broke"
		expect(#result.phases[1].samples):toEqual(0)
		expect(#result.samples):toEqual(0)
		local setup = phased(line, { { 1, 1 } })
		setup.setup = function(): ()
			error "no lab"
		end
		local blank = Benchmark.run(setup)
		expect(blank.failure):toContain "no lab"
		expect(#blank.phases):toEqual(2)
	end)
end)

return nil
