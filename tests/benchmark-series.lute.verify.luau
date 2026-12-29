--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local Benchmark = require "../src/benchmark"
local Lute = require "../src/lute"
local Verify = require "../src/core"
local Kit = require "./lib/phases-fixture"
type Timeline = Kit.Timeline
local timeline, clockOf, advance, execute, failsWith, phased =
	Kit.timeline, Kit.clockOf, Kit.advance, Kit.execute, Kit.failsWith, Kit.phased

describe("benchmark auxiliary series and percentiles", function()
	it("keeps recorded series raw in the evidence and shows them to the judge", function()
		local line = timeline()
		local seen: { [string]: { { number } } } = {}
		local spec: Benchmark.Spec = {
			name = "frames",
			unit = "milliseconds",
			warmup = 1,
			warmupScope = "sample",
			samples = 2,
			environment = { observed = "lab" },
			clock = clockOf(line),
			workload = function(_, sampler)
				advance(line, 1)
				sampler.series("frame", { 16, 17, 33 })
				sampler.series("count", { 3 })
			end,
			judge = function(view)
				seen = view.series
				return nil
			end,
		}
		local result = Benchmark.run(spec)
		expect(result.series.frame):toEqual { { 16, 17, 33 }, { 16, 17, 33 } }
		expect(seen.count):toEqual { { 3 }, { 3 } }
		local report = execute(spec)
		local input = assert(report.results[1].evidence).measurements[1].input
		expect(assert(input.series).frame):toEqual { { 16, 17, 33 }, { 16, 17, 33 } }
		local wire = Lute.decode(Lute.encode(report))
		local decoded = Verify.decode(wire)
		local restored = assert(decoded.results[1].evidence).measurements[1].input
		expect(assert(restored.series).count):toEqual { { 3 }, { 3 } }
	end)

	it("records series after the sample into the case or into the last phase", function()
		local plain = Benchmark.run {
			name = "counters",
			unit = "milliseconds",
			warmup = 1,
			warmupScope = "sample",
			samples = 2,
			environment = { observed = "lab" },
			workload = function() end,
			afterSample = function(_, sampler)
				sampler.series("leaked", { 0 })
			end,
		}
		expect(plain.series.leaked):toEqual { { 0 }, { 0 } }
		local line = timeline()
		local spec = phased(line, { { 1, 1 }, { 1, 1 } })
		spec.afterSample = function(_, sampler)
			sampler.series("leaked", { 2 })
		end
		local result = Benchmark.run(spec)
		expect(result.phases[2].series.leaked):toEqual { { 2 }, { 2 } }
		expect((next(result.phases[1].series))):toBeNil()
		expect((next(result.series))):toBeNil()
		spec.afterSample = function(_, sampler)
			sampler.series("leaked", { math.nan })
		end
		expect(Benchmark.run(spec).failure):toContain "finite"
	end)

	it("keeps phase series with their phase", function()
		local line = timeline()
		local spec = phased(line, { { 1, 1 }, { 1, 1 } })
		assert(spec.phases)[2].run = function(_, sampler)
			advance(line, 1)
			sampler.series("burst", { 1, 2 })
		end
		local result = Benchmark.run(spec)
		expect(result.phases[2].series.burst):toEqual { { 1, 2 }, { 1, 2 } }
		expect((next(result.phases[1].series))):toBeNil()
		expect((next(result.series))):toBeNil()
	end)

	it("refuses a series that is not finite numbers", function()
		local function recording(values: { number }, name: string): Benchmark.Result
			return Benchmark.run {
				name = "bad series",
				unit = "milliseconds",
				warmup = 0,
				samples = 1,
				environment = { observed = "lab" },
				workload = function(_, sampler)
					sampler.series(name, values)
				end,
			}
		end
		expect(recording({ math.nan }, "frame").failure):toContain "finite"
		expect(recording({ math.huge }, "frame").failure):toContain "finite"
		expect(recording({ 1 }, " ").failure):toContain "needs a name"
		expect(recording({ 1 }, "frame").failure):toBeNil()
		local forged = Verify.createHarness { now = constant(0) }
		forged:case("forged", function(context)
			context:measure("bench", "forged", {
				samples = { 1 },
				unit = "milliseconds",
				context = { environment = "lab", signal = "forged", timing = "observed" },
				series = { frame = { { 1, math.nan } } },
			}, { unit = "milliseconds", minimumSamples = 1, measureOnly = true })
		end)
		expect(forged:run({ executor = "phases-test" }).results[1].status):toEqual "failed"
	end)

	it("summarizes caller-chosen percentiles with nearest rank in the result and the report", function()
		local line = timeline()
		local index = 0
		local spec: Benchmark.Spec = {
			name = "ranks",
			unit = "milliseconds",
			warmup = 0,
			samples = 20,
			percentiles = { 90, 75 },
			environment = { observed = "lab" },
			clock = clockOf(line),
			workload = function()
				index += 1
				advance(line, index)
			end,
			budget = { maximum = 100 },
		}
		local result = Benchmark.run(spec)
		local entries = assert(result.summary.percentiles)
		expect(#entries):toEqual(2)
		expect(entries[1].percentile):toEqual(75)
		expect(entries[1].value):toBeCloseTo(15, 1e-9)
		expect(entries[2].percentile):toEqual(90)
		expect(entries[2].value):toBeCloseTo(18, 1e-9)
		local report = execute(spec)
		local evaluation = assert(report.results[1].evidence).measurements[1].evaluation
		expect(assert(evaluation.summary.percentiles)[1].percentile):toEqual(75)
		local decoded = Verify.decode(Lute.decode(Lute.encode(report)))
		local restored = assert(decoded.results[1].evidence).measurements[1].input
		expect(assert(restored.percentiles)):toEqual { 90, 75 }
		local invalid = table.clone(spec)
		invalid.percentiles = { 50, 50 }
		expect(failsWith(invalid, "unique")):toEqual(true)
		invalid.percentiles = { 0 }
		expect(failsWith(invalid, "greater than 0")):toEqual(true)
		invalid.percentiles = { 101 }
		expect(failsWith(invalid, "at most 100")):toEqual(true)
		invalid.percentiles = {}
		expect(failsWith(invalid, "nonempty")):toEqual(true)
	end)
end)

return nil
