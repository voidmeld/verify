--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect

local Verify = require "../src/core"
local Benchmark = require "../src/benchmark"

type Timeline = { now: number, calls: number }
type Probe = { readings: { Benchmark.HostLoad? }, calls: number }

local WARMUP = 2
local CONTENDED_BEFORE =
	"measurement:host_contended (load 24.00 on 12 cores before the samples, above the allowed 12.00; rerun when the host is quiet)"
local CONTENDED_AFTER =
	"measurement:host_contended (load 30.50 on 12 cores after the samples, above the allowed 12.00; rerun when the host is quiet)"

local function quiet(): Benchmark.HostLoad
	return { average = 3, cores = 12 }
end

local function probe(readings: { Benchmark.HostLoad? }): Probe
	return { readings = readings, calls = 0 }
end

local function loadOf(source: Probe): () -> Benchmark.HostLoad?
	return function(): Benchmark.HostLoad?
		source.calls += 1
		return source.readings[source.calls]
	end
end

local function spec(timeline: Timeline, durations: { number }, host: Benchmark.Host?): Benchmark.Spec
	local index = 0
	return {
		name = "workload",
		unit = "milliseconds",
		warmup = WARMUP,
		samples = #durations,
		workload = function()
			timeline.calls += 1
			if timeline.calls > WARMUP then
				index += 1
				timeline.now += durations[(index - 1) % #durations + 1] / 1000
			end
		end,
		budget = { p95 = 10 },
		environment = { observed = "lab-a", accepted = { "lab-a" } },
		clock = function()
			return timeline.now
		end,
		host = host,
	}
end

local function execute(benchmark: Benchmark.Spec): Verify.Report
	local harness = Verify.createHarness { now = constant(0) }
	harness:case("bench", Benchmark.case(benchmark))
	return harness:run { executor = "bench-test" }
end

local function within(): { number }
	return { 2, 2, 2, 2 }
end

local function over(): { number }
	return { 20, 20, 20, 20 }
end

describe("benchmark host contention guard", function()
	it("passes within budget on a quiet host and reads the load before and after the samples", function()
		local timeline = { now = 0, calls = 0 }
		local readings = probe { quiet(), quiet() }
		local report = execute(spec(timeline, within(), { load = loadOf(readings) }))
		local result = report.results[1]
		expect(result.status):toEqual "passed"
		expect(result.missingCapabilities):toEqual {}
		expect(readings.calls):toEqual(2)
		expect(timeline.calls):toEqual(WARMUP + 4)
		local measurement = assert(result.evidence).measurements[1]
		expect(measurement.evaluation.reason):toEqual "within_limits"
		expect(report.passed):toEqual(report.total)
	end)

	it("fails over budget on a quiet host", function()
		local readings = probe { quiet(), quiet() }
		local report = execute(spec({ now = 0, calls = 0 }, over(), { load = loadOf(readings) }))
		local result = report.results[1]
		expect(result.status):toEqual "failed"
		expect(result.missingCapabilities):toEqual {}
		expect(#result.failures):toEqual(1)
		expect(assert(result.evidence).measurements[1].evaluation.reason):toEqual "limit_exceeded"
	end)

	it("does not run the workload on a host that is contended before the samples", function()
		local timeline = { now = 0, calls = 0 }
		local readings = probe { { average = 24, cores = 12 } }
		local report = execute(spec(timeline, within(), { load = loadOf(readings) }))
		local result = report.results[1]
		expect(result.status):toEqual "unsupported"
		expect(result.missingCapabilities):toEqual { CONTENDED_BEFORE }
		expect(result.failures):toEqual {}
		expect(#assert(result.evidence).measurements):toEqual(0)
		expect(timeline.calls):toEqual(0)
		expect(readings.calls):toEqual(1)
		expect(report.passed):toEqual(0)
		expect(report.unsupported):toEqual(1)
		expect(report.passed == report.total):toEqual(false)
		local text = Verify.format(report)
		expect(text):toContain("missing: " .. CONTENDED_BEFORE)
		expect(string.find(text, "limit_exceeded", 1, true)):toBeNil()
	end)

	it("reports not measurable when the host is contended after samples within budget", function()
		local timeline = { now = 0, calls = 0 }
		local readings = probe { quiet(), { average = 30.5, cores = 12 } }
		local report = execute(spec(timeline, within(), { load = loadOf(readings) }))
		local result = report.results[1]
		expect(result.status):toEqual "unsupported"
		expect(result.missingCapabilities):toEqual { CONTENDED_AFTER }
		expect(result.failures):toEqual {}
		local measurement = assert(result.evidence).measurements[1]
		expect(#measurement.input.samples):toEqual(4)
		expect(measurement.evaluation.reason):toEqual "measured"
		expect(timeline.calls):toEqual(WARMUP + 4)
		expect(report.passed == report.total):toEqual(false)
	end)

	it("reports not measurable instead of over budget when the host is contended after the samples", function()
		local readings = probe { quiet(), { average = 30.5, cores = 12 } }
		local report = execute(spec({ now = 0, calls = 0 }, over(), { load = loadOf(readings) }))
		local result = report.results[1]
		expect(result.status):toEqual "unsupported"
		expect(result.missingCapabilities):toEqual { CONTENDED_AFTER }
		expect(result.failures):toEqual {}
		local measurement = assert(result.evidence).measurements[1]
		expect(#measurement.input.samples):toEqual(4)
		expect(measurement.limits.p95):toBeNil()
		expect(measurement.evaluation.reason):toEqual "measured"
		expect(#measurement.evaluation.violations):toEqual(0)
		expect(report.failed):toEqual(0)
		local text = Verify.format(report)
		expect(text):toContain("missing: " .. CONTENDED_AFTER)
		expect(text):toContain "workload [milliseconds] n=4 p50=20 p95=20 measured"
		expect(string.find(text, "limit_exceeded", 1, true)):toBeNil()
	end)

	it("keeps the raw result, refuses no baseline and never retries on a contended host", function()
		local timeline = { now = 0, calls = 0 }
		local contended = spec(timeline, over(), { load = loadOf(probe { quiet(), { average = 30.5, cores = 12 } }) })
		contended.baseline = {
			identity = "run-7",
			environment = "lab-a",
			unit = "milliseconds",
			metric = "p50",
			value = 2,
			tolerance = 0.1,
		}
		local judged = 0
		contended.judge = function(): string?
			judged += 1
			return "refused"
		end
		local result = Benchmark.run(contended)
		expect(result.attempts):toEqual(1)
		expect(#result.samples):toEqual(4)
		expect(#result.invalid):toEqual(1)
		expect(result.invalid[1].reason):toEqual "host_contended"
		expect(result.invalid[1].detail):toEqual "load 30.50 on 12 cores after the samples, above the allowed 12.00; rerun when the host is quiet"
		expect(assert(result.comparison).regressed):toEqual(true)
		expect(judged):toEqual(0)
		expect(timeline.calls):toEqual(WARMUP + 4)
		local again = spec(
			{ now = 0, calls = 0 },
			over(),
			{ load = loadOf(probe { quiet(), { average = 30.5, cores = 12 } }) }
		)
		again.baseline = contended.baseline
		local report = execute(again)
		expect(report.results[1].status):toEqual "unsupported"
		expect(report.results[1].failures):toEqual {}
	end)

	it("behaves as before without a probe and when the probe knows no load", function()
		local function outcome(durations: { number }, host: Benchmark.Host?): string
			return Verify.format(execute(spec({ now = 0, calls = 0 }, durations, host)))
		end
		local unknown: Benchmark.Host = {
			load = function(): Benchmark.HostLoad?
				return nil
			end,
		}
		local raising: Benchmark.Host = {
			load = function(): Benchmark.HostLoad?
				error "no load on this host"
			end,
		}
		local malformed: { Benchmark.HostLoad } = {
			{ average = 24, cores = 0 },
			{ average = -1, cores = 12 },
			{ average = math.nan, cores = 12 },
			{ average = 24, cores = math.huge },
		}
		for _, durations in { within(), over() } do
			local plain = outcome(durations, nil)
			expect(outcome(durations, unknown)):toEqual(plain)
			expect(outcome(durations, raising)):toEqual(plain)
			for _, reading in malformed do
				expect(outcome(durations, { load = loadOf(probe { reading, reading }) })):toEqual(plain)
			end
		end
		expect(execute(spec({ now = 0, calls = 0 }, within(), nil)).results[1].status):toEqual "passed"
		local failed = execute(spec({ now = 0, calls = 0 }, over(), nil)).results[1]
		expect(failed.status):toEqual "failed"
		expect(assert(failed.evidence).measurements[1].evaluation.reason):toEqual "limit_exceeded"
	end)

	it("lets the caller set the load allowed for each core", function()
		local function statusAt(average: number, maximumLoadPerCore: number?): Verify.CaseResult
			local reading: Benchmark.HostLoad = { average = average, cores = 12 }
			local host: Benchmark.Host = {
				load = loadOf(probe { reading, reading }),
				maximumLoadPerCore = maximumLoadPerCore,
			}
			return execute(spec({ now = 0, calls = 0 }, within(), host)).results[1]
		end
		expect(statusAt(12, nil).status):toEqual "passed"
		expect(statusAt(12.01, nil).status):toEqual "unsupported"
		expect(statusAt(14, 1.5).status):toEqual "passed"
		local busy = statusAt(19, 1.5)
		expect(busy.status):toEqual "unsupported"
		expect(busy.missingCapabilities[1]):toContain "load 19.00 on 12 cores before the samples, above the allowed 18.00"
		for _, value in { 0, -1, math.huge } do
			expect(function()
				Benchmark.case(
					spec({ now = 0, calls = 0 }, within(), { load = loadOf(probe {}), maximumLoadPerCore = value })
				)
			end):toThrow "host.maximumLoadPerCore"
		end
	end)

	it("names contention beside a passed deadline", function()
		local timeline = { now = 0, calls = 0 }
		local slow = spec(
			timeline,
			{ 600, 600, 600, 600 },
			{ load = loadOf(probe { quiet(), { average = 30.5, cores = 12 } }) }
		)
		slow.deadlineSeconds = 1
		slow.budget = { p95 = 2000 }
		local result = execute(slow).results[1]
		expect(result.status):toEqual "unsupported"
		expect(result.missingCapabilities):toEqual {
			"measurement:insufficient_samples",
			"measurement:deadline_exceeded",
			CONTENDED_AFTER,
		}
		expect(result.failures):toEqual {}
	end)

	it("judges no phase budget on a contended host", function()
		local function phased(readings: { Benchmark.HostLoad? }): Verify.CaseResult
			local timeline = { now = 0, calls = 0 }
			local phases: { Benchmark.Phase } = {
				{
					name = "build",
					run = function()
						timeline.now += 0.02
					end,
					budget = { p95 = 10 },
				},
				{
					name = "drain",
					run = function()
						timeline.now += 0.001
					end,
					budget = { p95 = 10 },
				},
			}
			return execute({
				name = "screen",
				unit = "milliseconds",
				warmup = 0,
				samples = 3,
				phases = phases,
				environment = { observed = "lab-a" },
				clock = function()
					return timeline.now
				end,
				host = { load = loadOf(probe(readings)) },
			}).results[1]
		end
		local settled = phased { quiet(), quiet() }
		expect(settled.status):toEqual "failed"
		expect(assert(settled.evidence).measurements[1].evaluation.reason):toEqual "limit_exceeded"
		local busy = phased { quiet(), { average = 30.5, cores = 12 } }
		expect(busy.status):toEqual "unsupported"
		expect(busy.missingCapabilities):toEqual { CONTENDED_AFTER }
		expect(busy.failures):toEqual {}
		local measurements = assert(busy.evidence).measurements
		expect(#measurements):toEqual(2)
		expect(measurements[1].name):toEqual "screen/build"
		expect(measurements[1].evaluation.reason):toEqual "measured"
		expect(measurements[2].evaluation.reason):toEqual "measured"
	end)

	it("marks a collection member on a contended host not measurable", function()
		local timeline = { now = 0, calls = 0 }
		local guarded = spec(timeline, over(), { load = loadOf(probe { quiet(), { average = 30.5, cores = 12 } }) })
		local collection: Benchmark.Collection = {
			name = "suite",
			yardstick = {
				run = function()
					timeline.now += 0.001
				end,
				samples = 2,
				maxSpread = 5,
				maxDrift = 5,
			},
			benchmarks = { guarded },
			clock = function()
				return timeline.now
			end,
		}
		local harness = Verify.createHarness { now = constant(0) }
		harness:case("group", Benchmark.collection(collection))
		local result = harness:run({ executor = "bench-test" }).results[1]
		expect(result.status):toEqual "unsupported"
		expect(result.missingCapabilities):toEqual { CONTENDED_AFTER }
		expect(result.failures):toEqual {}
	end)
end)

return nil
