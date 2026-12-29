--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect

local Verify = require "../src/core"
local Benchmark = require "../src/benchmark"
local Kit = require "./lib/benchmark-fixture"
local timeline, execute = Kit.timeline, Kit.execute

type Probe = { readings: { Benchmark.HostLoad? }, calls: number }

local WARMUP = 2
local CONTENDED_BEFORE =
	"measurement:host_contended (load 24.00 on 12 cores before the samples, above the allowed 12.00; rerun when the host is quiet)"
local CONTENDED_AFTER =
	"measurement:host_contended (load 30.50 on 12 cores after the samples, above the allowed 12.00; rerun when the host is quiet)"

local QUIET: Benchmark.HostLoad = { average = 3, cores = 12 }
local BUSY: Benchmark.HostLoad = { average = 30.5, cores = 12 }
local WITHIN, OVER = { 2, 2, 2, 2 }, { 20, 20, 20, 20 }

local function probe(readings: { Benchmark.HostLoad? }): Probe
	return { readings = readings, calls = 0 }
end

local function loadOf(source: Probe): () -> Benchmark.HostLoad?
	return function(): Benchmark.HostLoad?
		source.calls += 1
		return source.readings[source.calls]
	end
end

local function guarded(line: Kit.Timeline, durations: { number }, readings: Probe): Benchmark.Spec
	return Kit.spec(line, durations, { host = { load = loadOf(readings) } })
end

local function expectNotMeasurable(result: Verify.CaseResult, reasons: { string })
	expect(result.status):toEqual "unsupported"
	expect(result.missingCapabilities):toEqual(reasons)
	expect(result.failures):toEqual {}
end

describe("benchmark host contention guard", function()
	it("passes within budget on a quiet host and reads the load before and after the samples", function()
		local line = timeline()
		local readings = probe { QUIET, QUIET }
		local report = execute(guarded(line, WITHIN, readings))
		local result = report.results[1]
		expect(result.status):toEqual "passed"
		expect(result.missingCapabilities):toEqual {}
		expect(readings.calls):toEqual(2)
		expect(line.calls):toEqual(WARMUP + 4)
		local measurement = assert(result.evidence).measurements[1]
		expect(measurement.evaluation.reason):toEqual "within_limits"
		expect(report.passed):toEqual(report.total)
	end)

	it("fails over budget on a quiet host", function()
		local readings = probe { QUIET, QUIET }
		local report = execute(guarded(timeline(), OVER, readings))
		local result = report.results[1]
		expect(result.status):toEqual "failed"
		expect(result.missingCapabilities):toEqual {}
		expect(#result.failures):toEqual(1)
		expect(assert(result.evidence).measurements[1].evaluation.reason):toEqual "limit_exceeded"
	end)

	it("does not run the workload on a host that is contended before the samples", function()
		local line = timeline()
		local readings = probe { { average = 24, cores = 12 } }
		local report = execute(guarded(line, WITHIN, readings))
		local result = report.results[1]
		expectNotMeasurable(result, { CONTENDED_BEFORE })
		expect(#assert(result.evidence).measurements):toEqual(0)
		expect(line.calls):toEqual(0)
		expect(readings.calls):toEqual(1)
		expect(report.passed):toEqual(0)
		expect(report.unsupported):toEqual(1)
		expect(report.passed == report.total):toEqual(false)
		local text = Verify.format(report)
		expect(text):toContain("missing: " .. CONTENDED_BEFORE)
		expect(string.find(text, "limit_exceeded", 1, true)):toBeNil()
	end)

	it("reports not measurable when the host is contended after samples within budget", function()
		local line = timeline()
		local readings = probe { QUIET, BUSY }
		local report = execute(guarded(line, WITHIN, readings))
		local result = report.results[1]
		expectNotMeasurable(result, { CONTENDED_AFTER })
		local measurement = assert(result.evidence).measurements[1]
		expect(#measurement.input.samples):toEqual(4)
		expect(measurement.evaluation.reason):toEqual "measured"
		expect(line.calls):toEqual(WARMUP + 4)
		expect(report.passed == report.total):toEqual(false)
	end)

	it("reports not measurable instead of over budget when the host is contended after the samples", function()
		local readings = probe { QUIET, BUSY }
		local report = execute(guarded(timeline(), OVER, readings))
		local result = report.results[1]
		expectNotMeasurable(result, { CONTENDED_AFTER })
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
		local line = timeline()
		local contended = guarded(line, OVER, probe { QUIET, BUSY })
		contended.baseline = Kit.makeBaseline(2, 0.1)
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
		expect(line.calls):toEqual(WARMUP + 4)
		local again = guarded(timeline(), OVER, probe { QUIET, BUSY })
		again.baseline = contended.baseline
		local report = execute(again)
		expect(report.results[1].status):toEqual "unsupported"
		expect(report.results[1].failures):toEqual {}
	end)

	it("behaves as before without a probe and when the probe knows no load", function()
		local function outcome(durations: { number }, host: Benchmark.Host?): string
			return Verify.format(execute(Kit.spec(timeline(), durations, { host = host })))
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
		for _, durations in { WITHIN, OVER } do
			local plain = outcome(durations, nil)
			expect(outcome(durations, unknown)):toEqual(plain)
			expect(outcome(durations, raising)):toEqual(plain)
			for _, reading in malformed do
				expect(outcome(durations, { load = loadOf(probe { reading, reading }) })):toEqual(plain)
			end
		end
		expect(execute(Kit.spec(timeline(), WITHIN)).results[1].status):toEqual "passed"
		local failed = execute(Kit.spec(timeline(), OVER)).results[1]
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
			return execute(Kit.spec(timeline(), WITHIN, { host = host })).results[1]
		end
		expect(statusAt(12, nil).status):toEqual "passed"
		expect(statusAt(12.01, nil).status):toEqual "unsupported"
		expect(statusAt(14, 1.5).status):toEqual "passed"
		local busy = statusAt(19, 1.5)
		expect(busy.status):toEqual "unsupported"
		expect(busy.missingCapabilities[1]):toContain "load 19.00 on 12 cores before the samples, above the allowed 18.00"
		for _, value in { 0, -1, math.huge } do
			local host: Benchmark.Host = { load = loadOf(probe {}), maximumLoadPerCore = value }
			Brief.throws("host.maximumLoadPerCore", Benchmark.case, Kit.spec(timeline(), WITHIN, { host = host }))
		end
	end)

	it("names contention beside a passed deadline", function()
		local line = timeline()
		local slow = guarded(line, { 600, 600, 600, 600 }, probe { QUIET, BUSY })
		slow.deadlineSeconds = 1
		slow.budget = { p95 = 2000 }
		local result = execute(slow).results[1]
		expectNotMeasurable(
			result,
			{ "measurement:insufficient_samples", "measurement:deadline_exceeded", CONTENDED_AFTER }
		)
	end)

	it("judges no phase budget on a contended host", function()
		local function phased(readings: { Benchmark.HostLoad? }): Verify.CaseResult
			local line = timeline()
			local function phase(name: string, seconds: number): Benchmark.Phase
				return {
					name = name,
					run = function()
						line.now += seconds
					end,
					budget = { p95 = 10 },
				}
			end
			return execute({
				name = "screen",
				unit = "milliseconds",
				warmup = 0,
				samples = 3,
				phases = { phase("build", 0.02), phase("drain", 0.001) },
				environment = { observed = "lab-a" },
				clock = function()
					return line.now
				end,
				host = { load = loadOf(probe(readings)) },
			}).results[1]
		end
		local settled = phased { QUIET, QUIET }
		expect(settled.status):toEqual "failed"
		expect(assert(settled.evidence).measurements[1].evaluation.reason):toEqual "limit_exceeded"
		local busy = phased { QUIET, BUSY }
		expectNotMeasurable(busy, { CONTENDED_AFTER })
		local measurements = assert(busy.evidence).measurements
		expect(#measurements):toEqual(2)
		expect(measurements[1].name):toEqual "screen/build"
		expect(measurements[1].evaluation.reason):toEqual "measured"
		expect(measurements[2].evaluation.reason):toEqual "measured"
	end)

	it("marks a collection member on a contended host not measurable", function()
		local line = timeline()
		local member = guarded(line, OVER, probe { QUIET, BUSY })
		local collection: Benchmark.Collection = {
			name = "suite",
			yardstick = {
				run = function()
					line.now += 0.001
				end,
				samples = 2,
				maxSpread = 5,
				maxDrift = 5,
			},
			benchmarks = { member },
			clock = function()
				return line.now
			end,
		}
		local harness = Verify.createHarness { now = constant(0) }
		harness:case("group", Benchmark.collection(collection))
		local result = harness:run({ executor = "bench-test" }).results[1]
		expectNotMeasurable(result, { CONTENDED_AFTER })
	end)
end)

return nil
