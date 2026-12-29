--!strict

local Brief = require "../brief"

local constant = Brief.constant

local Benchmark = require "../../src/benchmark"

local Verify = require "../../src/core"

export type Timeline = { now: number }

local function timeline(): Timeline
	return { now = 0 }
end

local function clockOf(line: Timeline): () -> number
	return function()
		return line.now
	end
end

local function advance(line: Timeline, milliseconds: number)
	line.now += milliseconds / 1000
end

local function execute(spec: Benchmark.Spec): Verify.Report
	local harness = Verify.createHarness { now = constant(0) }
	harness:case("bench", Benchmark.case(spec))
	return harness:run { executor = "phases-test" }
end

local function failsWith(spec: Benchmark.Spec, text: string): boolean
	local ok, thrown: unknown = pcall(Benchmark.run, spec)
	return not ok and string.find(tostring(thrown), text, 1, true) ~= nil
end

local function phased(line: Timeline, durations: { { number } }, warmup: number?): Benchmark.Spec
	local skipped = if warmup ~= nil then warmup else 1
	local created = 0
	local function duration(position: number): number
		local row = durations[created - skipped]
		return if row ~= nil then row[position] else 0
	end
	local phases: { Benchmark.Phase } = {
		{
			name = "cold",
			run = function(state: unknown)
				advance(line, duration(1))
				assert(type(state) == "table")
			end,
			budget = { p95 = 10 },
		},
		{
			name = "steady",
			run = function()
				advance(line, duration(2))
			end,
			budget = { p95 = 10 },
		},
	}
	return {
		name = "scenario",
		unit = "milliseconds",
		warmup = skipped,
		warmupScope = "sample",
		samples = #durations,
		environment = { observed = "lab" },
		clock = clockOf(line),
		setup = function()
			created = 0
		end,
		beforeSample = function()
			created += 1
			return { id = created, log = {} }
		end,
		phases = phases,
	}
end

return {
	timeline = timeline,
	clockOf = clockOf,
	advance = advance,
	execute = execute,
	failsWith = failsWith,
	phased = phased,
}
