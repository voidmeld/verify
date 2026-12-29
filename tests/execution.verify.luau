--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Host = require "./fake-host"
local Verify = require "../src/core"
local ReportModel = require "../src/core/report"
local Kit = require "./lib/execution-fixture"
type Take = () -> Verify.PlanBatch?
type Deliver = (number, Verify.BatchOutcome) -> ()

local PLAN, QUEUE_PLAN, UNITS, failingUnit = Kit.PLAN, Kit.QUEUE_PLAN, Kit.UNITS, Kit.failingUnit
local run, withPolicy, statusOf, hasFact, factDetail =
	Kit.run, Kit.withPolicy, Kit.statusOf, Kit.hasFact, Kit.factDetail
local function noop() end

local function note(list: { string }, text: string): () -> ()
	return function()
		table.insert(list, text)
	end
end

local function raising(message: string): () -> ()
	return function()
		error(message, 0)
	end
end

local function queued(host: Verify.Host): Verify.Host
	host.runQueue = function(_parallel: number, take: Take, deliver: Deliver)
		while true do
			local batch = take()
			if batch == nil then
				break
			end
			deliver(batch.index, host.runBatch(batch))
		end
	end
	return host
end

describe("queued execution", function()
	it("preserves ordering, fail-fast, cancellation, deadlines, retries and rejects bad queue outcomes", function()
		local revHost = queued(Host.create { units = UNITS })
		revHost.runQueue = function(_parallel: number, take: Take, deliver: Deliver)
			local pending: { Verify.PlanBatch } = {}
			while true do
				local batch = take()
				if batch == nil then
					break
				end
				table.insert(pending, batch)
			end
			for i = #pending, 1, -1 do
				deliver(pending[i].index, revHost.runBatch(pending[i]))
			end
		end
		local actual = Verify.execute(QUEUE_PLAN, revHost, { batchCount = 4, parallel = 2 })
		local expected = run(QUEUE_PLAN, { units = UNITS }, { batchCount = 4, parallel = 1 })
		expect(ReportModel.canonical(actual.report)):toEqual(ReportModel.canonical(expected.report))
		for i, attempt in actual.attempts do
			expect(attempt.batchIndex):toEqual(i)
		end

		local failUnits = failingUnit "alpha/one"
		local ff = Verify.execute(
			withPolicy(QUEUE_PLAN, { failFast = true }),
			queued(Host.create { units = failUnits }),
			{ batchCount = 4, parallel = 2 }
		)
		assert(
			ff.report.failed == 1 and ff.report.skipped == 3 and #ff.attempts == 1 and hasFact(ff, "fail-fast-stopped")
		)

		local canc = Verify.execute(
			QUEUE_PLAN,
			queued(Host.create { units = UNITS, cancelAfter = 2 }),
			{ batchCount = 4, parallel = 2 }
		)
		assert(canc.report.passed == 2 and canc.report.cancelled == 2 and #canc.attempts == 2)

		local dropHost = queued(Host.create { units = UNITS })
		dropHost.runQueue = function(_parallel, take)
			take()
		end
		local dropped = Verify.execute(QUEUE_PLAN, dropHost, { batchCount = 4, parallel = 2 })
		assert(dropped.report.failed == 4 and hasFact(dropped, "missing-batch-outcome"))

		local dlHost = queued(Host.create { units = UNITS, latency = { ["batch-1"] = 1 } })
		local runBatch, deadlines: { number } = dlHost.runBatch, {}
		dlHost.runBatch = function(batch)
			table.insert(deadlines, assert(batch.deadlineSeconds))
			return runBatch(batch)
		end
		local dl = Verify.execute(
			withPolicy(QUEUE_PLAN, { runDeadlineSeconds = 0.5 }),
			dlHost,
			{ batchCount = 4, parallel = 2 }
		)
		assert(
			#deadlines == 1
				and deadlines[1] > 0
				and deadlines[1] < 0.5
				and dl.report.passed == 1
				and dl.report.timedOut == 3
		)

		local extraHost = queued(Host.create { units = UNITS })
		local dispatch = assert(extraHost.runQueue)
		extraHost.runQueue = function(parallel: number, take: Take, deliver: Deliver)
			deliver(99, { status = "faulted", detail = "foreign outcome" })
			dispatch(parallel, take, deliver)
		end
		local extra = Verify.execute(QUEUE_PLAN, extraHost, { batchCount = 4, parallel = 2 })
		assert(extra.report.passed == 4 and extra.report.failed == 1 and hasFact(extra, "unexpected-batch-outcome"))

		local fault: Host.Fault = { batch = "batch-1", attempt = 1, status = "faulted", detail = "worker vanished" }
		local retried = Verify.execute(
			withPolicy(QUEUE_PLAN, { retry = { maxAttempts = 2, on = { "faulted" } } }),
			queued(Host.create { units = UNITS, faults = { fault } }),
			{ batchCount = 4, parallel = 2 }
		)
		assert(retried.report.passed == 4 and #retried.attempts == 5 and retried.attempts[5].attempt == 2)
	end)
end)

describe("focused runs, equivalence and capability negotiation", function()
	it("distinguishes focused vs complete runs and preserves equivalence across parallelism", function()
		local focused = run(PLAN, { units = UNITS }, { selection = { ids = { "beta/one" } } })
		assert(
			not focused.provenance.complete
				and focused.provenance.unitCount == 1
				and focused.provenance.planUnitCount == 4
				and focused.report.failed == 0
				and hasFact(focused, "focused-run")
		)
		expect(factDetail(focused, "focused-run")):toContain "is not the plan"

		local whole = run(PLAN, { units = UNITS })
		assert(
			whole.provenance.complete
				and whole.provenance.unitCount == whole.provenance.planUnitCount
				and not hasFact(whole, "focused-run")
		)

		local all = run(
			PLAN,
			{ units = UNITS },
			{ selection = { ids = { "alpha/one", "alpha/two", "beta/one", "gamma/one" } } }
		)
		assert(all.provenance.complete and not hasFact(all, "focused-run"))
		expect(run(PLAN, { units = UNITS }, { selection = { tags = { "slow" } } }).provenance.complete):toEqual(false)

		for _, fails in { false, true } do
			local units = if fails then failingUnit "beta/one" else UNITS
			local serial = run(PLAN, { units = units }, { batchCount = 1, parallel = 1 })
			assert(
				serial.provenance.parallelism == 1
					and serial.report.passed == (if fails then 3 else 4)
					and serial.report.failed == (if fails then 1 else 0)
			)
			for count = 2, 5 do
				local par = run(
					PLAN,
					{ units = units, maxParallelBatches = count, completionOrder = "reverse" },
					{ batchCount = count, parallel = count }
				)
				expect(ReportModel.canonical(par.report)):toEqual(ReportModel.canonical(serial.report))
				assert(
					par.provenance.parallelism == count and par.provenance.planDigest == serial.provenance.planDigest
				)
			end
		end

		local capped = run(PLAN, { units = UNITS, maxParallelBatches = 2 }, { batchCount = 4, parallel = 8 })
		assert(capped.provenance.parallelism == 2 and capped.report.passed == 4)
	end)

	it("negotiates unit and plan capabilities without dispatching unservable units", function()
		local host = Host.create { units = UNITS, capabilities = { "in-memory" } }
		local plan = table.clone(PLAN)
		plan.units = {
			{ id = "alpha/one", locator = "alpha/one.verify.luau" },
			{ id = "beta/one", locator = "beta/one.verify.luau", requires = { "engine-datamodel" } },
		}
		local exec = Verify.execute(plan, host)
		assert(
			statusOf(exec.report, "unit:beta/one:unsupported") == "unsupported"
				and exec.report.unsupported == 1
				and exec.report.passed == 1
		)
		assert(
			hasFact(exec, "capability-missing")
				and table.find(host.dispatched, "batch-1") ~= nil
				and #host.dispatched == 1
		)

		local declared = run(PLAN, { units = UNITS, capabilities = { "in-memory", "worker" } })
		expect(declared.capabilities):toEqual { "in-memory", "worker" }
		expect(declared.report.capabilities):toEqual { "in-memory", "worker" }

		local unservable = table.clone(PLAN)
		unservable.requires = { "engine-datamodel" }
		local unsup = run(unservable, { units = UNITS })
		assert(unsup.report.unsupported == 4 and unsup.report.passed == 0 and hasFact(unsup, "plan-capability-missing"))
	end)
end)

describe("provenance, artifacts and fixtures", function()
	it("stamps provenance, routes artifacts through sinks and attributes fake-host locators", function()
		local exec = run(PLAN, { units = UNITS })
		local env = exec.report.environment
		assert(
			env["verify.plan"] == "example"
				and env["verify.planDigest"] == exec.provenance.planDigest
				and env["verify.planSchema"] == "1"
				and env["verify.executionSchema"] == "1"
		)
		assert(exec.provenance.unitCount == 4 and exec.provenance.host == "fake")

		local emitUnits: { [string]: Host.UnitRun } = {
			["alpha/one"] = function(h)
				h:case("emits", function(ctx)
					ctx:artifact("trace", "trace.json", "application/json")
				end)
			end,
		}
		local singlePlan: Verify.PlanDraft = { id = "p", units = { { id = "alpha/one", locator = "a.verify.luau" } } }
		local routed = run(singlePlan, { units = emitUnits, artifactPrefix = "store://" })
		local art = routed.report.results[1].artifacts[1]
		assert(art.reference == "store://a.verify.luau::emits/trace.json" and art.mediaType == "application/json")

		local refused = run(singlePlan, { units = emitUnits, artifactFailsFor = "trace" })
		assert(
			refused.report.results[1].artifacts[1].reference == "trace.json"
				and hasFact(refused, "artifact-sink-failed")
		)

		local attrPlan: Verify.PlanDraft = {
			id = "attribution",
			units = {
				{ id = "alpha/one", locator = "alpha/one.verify.luau" },
				{ id = "alpha/two", locator = "alpha/two.verify.luau" },
			},
		}
		local attr = run(attrPlan, { units = {
			["alpha/one"] = function(h)
				h:case("runs", noop)
			end,
		} })
		assert(
			attr.report.results[1].source == "alpha/one.verify.luau"
				and attr.report.results[2].source == "alpha/two.verify.luau"
				and attr.report.results[1].id == "alpha/one.verify.luau::runs"
		)
	end)

	it(
		"acquires and releases fixtures LIFO, aborts on setup failure and keeps releasing after cleanup failure",
		function()
			local order: { string } = {}
			local function noted(name: string): Verify.Fixture
				return {
					name = name,
					acquire = note(order, "acquire " .. name),
					release = note(order, "release " .. name),
				}
			end
			local ok = run(PLAN, { units = UNITS }, { fixtures = { noted "outer", noted "inner" } })
			expect(order):toEqual { "acquire outer", "acquire inner", "release inner", "release outer" }
			expect(ok.report.passed):toEqual(4)

			local host, released = Host.create { units = UNITS }, false
			local setupFail = Verify.execute(PLAN, host, {
				fixtures = {
					{
						name = "outer",
						acquire = noop,
						release = function()
							released = true
						end,
					},
					{ name = "broken", acquire = raising "no environment" },
				},
			})
			assert(#host.dispatched == 0 and released and hasFact(setupFail, "fixture-setup-failed"))
			assert(
				statusOf(setupFail.report, "execution:fixture-setup-failed:broken") == "failed"
					and statusOf(setupFail.report, "unit:alpha/one:not-dispatched") == "cancelled"
			)
			assert(
				setupFail.report.cancelled == 4
					and setupFail.report.total == 5
					and setupFail.report.results[5].failures[1].message == "no environment"
			)

			local releases: { string } = {}
			local cleanFail = run(PLAN, { units = UNITS }, {
				fixtures = {
					{ name = "outer", acquire = noop, release = note(releases, "outer") },
					{ name = "middle", acquire = noop, release = raising "release refused" },
					{ name = "inner", acquire = noop, release = note(releases, "inner") },
				},
			})
			expect(releases):toEqual { "inner", "outer" }
			assert(
				statusOf(cleanFail.report, "execution:fixture-cleanup-failed:middle") == "failed"
					and cleanFail.report.passed == 4
					and cleanFail.report.total == 5
			)
			expect(cleanFail.report.results[5].failures[1].message):toEqual "release refused"
		end
	)
end)

return nil
