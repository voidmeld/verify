--!strict

local process = require "@std/process"
local Verify = require "../src/core"
local Benchmark = require "../src/benchmark"
local Lute = require "../src/lute"

local SECONDS_PER_STEP = 1e-7

local steps = 0
local function counted(): number
	return steps * SECONDS_PER_STEP
end
local clock: () -> number = if process.args[2] == "--wall" then os.clock else counted

local function ascending(left: number, right: number): boolean
	steps += 1
	return left < right
end

local data: { number } = {}
for index = 1, 2000 do
	data[index] = (index * 7919) % 1009
end

local harness = Verify.createHarness { now = clock }
harness:case(
	"sort 2000 numbers",
	Benchmark.case {
		name = "sort",
		unit = "milliseconds",
		warmup = 3,
		samples = 15,
		iterations = 5,
		workload = function()
			local copy = table.clone(data)
			table.sort(copy, ascending)
		end,
		clock = clock,
		budget = { p95 = 250, maximum = 1000 },
		environment = { observed = "example-machine", accepted = { "example-machine" } },
		yardstick = {
			run = function()
				local total = 0
				for index = 1, 20000 do
					total += index % 7
					steps += 1
				end
			end,
			samples = 5,
			maxSpread = 50,
			maxDrift = 50,
		},
	}
)

local report = harness:run { executor = "benchmark-example" }
print(Verify.format(report))
local measurement = assert(report.results[1].evidence).measurements[1]
print(
	("%d raw samples kept; p50 %.4f %s, p95 %.4f %s"):format(
		#measurement.input.samples,
		measurement.evaluation.summary.p50 or 0,
		measurement.input.unit,
		measurement.evaluation.summary.p95 or 0,
		measurement.input.unit
	)
)
assert(report.passed == report.total, "the benchmark did not pass")

local sample: { number } = {}
local phases: { Benchmark.Phase } = {
	{
		name = "sort",
		run = function()
			table.sort(sample, ascending)
		end,
		budget = { p95 = 250 },
	},
	{
		name = "scan",
		run = function(_state: unknown, sampler: Benchmark.Sampler)
			local largest: { number } = {}
			for _, value in sample do
				steps += 1
				largest[1] = math.max(largest[1] or 0, value)
			end
			sampler.series("largest", largest)
		end,
		budget = { p95 = 250 },
	},
}

local screen: Benchmark.Spec = {
	name = "screen",
	unit = "milliseconds",
	warmup = 2,
	warmupScope = "sample",
	samples = 8,
	environment = { observed = "example-machine" },
	clock = clock,
	beforeSample = function()
		sample = table.clone(data)
		return sample
	end,
	phases = phases,
}

local stored = Benchmark.store("baseline", { Benchmark.run(screen) })
local baseline = Benchmark.decode(Lute.parse(Lute.encode(stored)))
local candidate = Benchmark.store("candidate", { Benchmark.run(screen) })
local comparison = Benchmark.compare(baseline, candidate, { rule = { ratio = 5, floor = 25 } })
print(Verify.format(comparison))
assert(comparison.passed == comparison.total, "the candidate regressed")
local spread = Benchmark.spread { baseline, candidate }
print(("%d measurements across %d runs"):format(#spread.noise, spread.runs))
