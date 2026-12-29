--!strict

local Benchmark = require "../../src/benchmark"

local Verify = require "../../src/core"

local Test = require "../harness"
local expect = Test.expect

export type Timeline = { now: number, calls: number }

export type Extra = {
	maxSpread: number?,
	environment: { observed: string, accepted: { string }? }?,
	baseline: Benchmark.Baseline?,
	acceptedBaselines: { string }?,
	yardstick: Benchmark.Yardstick?,
	deadlineSeconds: number?,
	host: Benchmark.Host?,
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
		host = more.host,
	}
	return result
end

local function execute(benchmark: Benchmark.Spec): Verify.Report
	local harness = Verify.createHarness { now = frozen }
	harness:case("bench", Benchmark.case(benchmark))
	return harness:run { executor = "bench-test" }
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

local function lab(name: string, samples: number, warmup: number?, scope: Benchmark.WarmupScope?): Benchmark.Spec
	return {
		name = name,
		unit = "milliseconds",
		warmup = warmup or 0,
		warmupScope = scope,
		samples = samples,
		environment = { observed = "lab" },
		workload = function() end,
	}
end

local function refuses<A...>(callback: (A...) -> ...unknown, ...: A...)
	expect((pcall(callback, ...))):toBe(false)
end

local function failedWith(result: Verify.CaseResult, needle: string)
	expect(result.status):toEqual "failed"
	expect(result.failures[1].message):toContain(needle)
end

return {
	timeline = timeline,
	frozen = frozen,
	spec = spec,
	execute = execute,
	makeBaseline = makeBaseline,
	lab = lab,
	refuses = refuses,
	failedWith = failedWith,
}
