--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Host = require "./fake-host"
local Verify = require "../src/core"
local Execution = require "../src/core/execution"
local Plan = require "../src/core/plan"
local Kit = require "./lib/execution-fixture"
local passing, failing, withPolicy, statusOf, hasFact, factDetail =
	Kit.passing, Kit.failing, Kit.withPolicy, Kit.statusOf, Kit.hasFact, Kit.factDetail
local FAULTED: Verify.BatchStatus = "faulted"
local TIMED_OUT: Verify.BatchStatus = "timed_out"
local RETURNED: Verify.BatchStatus = "returned"

local function frozen(): number
	return 0
end

local UNITS: { [string]: Host.UnitRun } = {
	["alpha/one"] = passing "alpha one",
	["alpha/two"] = passing "alpha two",
	["beta/one"] = passing "beta one",
	["gamma/one"] = passing "gamma one",
}
local PLAN: Verify.PlanDraft = {
	id = "example",
	units = {
		{ id = "alpha/one", locator = "alpha/one.verify.luau", group = "alpha" },
		{ id = "alpha/two", locator = "alpha/two.verify.luau", group = "alpha" },
		{ id = "beta/one", locator = "beta/one.verify.luau", group = "beta" },
		{ id = "gamma/one", locator = "gamma/one.verify.luau", group = "gamma" },
	},
}
local QUEUE_PLAN: Verify.PlanDraft = { id = "queued-example", units = {} }
for _, entry in PLAN.units do
	table.insert(QUEUE_PLAN.units, { id = entry.id, locator = entry.locator })
end

describe("retry policy and transport faults", function()
	it("retries declared infrastructure faults, enforces ceilings and detects attempt disagreement", function()
		local failUnits = table.clone(UNITS)
		failUnits["alpha/one"] = failing "alpha one"
		local verdictFail = Verify.execute(
			withPolicy(PLAN, { retry = { maxAttempts = 3, on = { "faulted", "timed_out" } } }),
			Host.create { units = failUnits },
			{ batchCount = 4 }
		)
		assert(verdictFail.report.failed == 1 and not hasFact(verdictFail, "retry-performed"))
		for _, rec in verdictFail.batches do
			expect(rec.attempts):toEqual(if rec.dispatched then 1 else 0)
		end

		local retryPlan = withPolicy(PLAN, { retry = { maxAttempts = 3, on = { "faulted" } } })
		local h1 = Host.create {
			units = UNITS,
			faults = { { batch = "batch-1", attempt = 1, status = FAULTED, detail = "worker vanished" } },
		}
		local r1 = Verify.execute(retryPlan, h1, { batchCount = 2 })
		assert(h1.attemptsOf "batch-1" == 2 and h1.attemptsOf "batch-2" == 1 and #r1.attempts == 3)
		assert(
			r1.attempts[1].status == "faulted"
				and r1.attempts[1].detail == "worker vanished"
				and not r1.attempts[1].adopted
		)
		assert(
			r1.attempts[2].status == "returned"
				and r1.attempts[2].adopted
				and hasFact(r1, "retry-performed")
				and r1.report.passed == 4
				and r1.report.failed == 0
		)

		local h2 = Host.create {
			units = UNITS,
			faults = { { batch = "batch-1", status = FAULTED, detail = "worker vanished" } },
		}
		local r2 = Verify.execute(
			withPolicy(PLAN, { retry = { maxAttempts = 2, on = { "faulted" } } }),
			h2,
			{ batchCount = 2 }
		)
		assert(
			h2.attemptsOf "batch-1" == 2
				and hasFact(r2, "batch-not-returned")
				and r2.report.failed == 2
				and r2.report.passed == 2
		)

		local h3 = Host.create {
			units = UNITS,
			faults = { { batch = "batch-1", status = TIMED_OUT, detail = "the batch deadline elapsed" } },
		}
		local r3 = Verify.execute(retryPlan, h3, { batchCount = 2 })
		assert(h3.attemptsOf "batch-1" == 1 and r3.report.timedOut == 2)

		local disagreeing = Verify.syntheticReport {
			executor = "fake",
			environment = { runtime = "fake" },
			capabilities = { "in-memory" },
			id = "alpha/one::alpha one",
			name = "alpha one",
			status = "failed",
			phase = "case",
			message = "it failed the first time",
		}
		local h4 = Host.create {
			units = UNITS,
			faults = {
				{
					batch = "batch-1",
					attempt = 1,
					status = FAULTED,
					detail = "worker vanished after reporting",
					report = disagreeing,
				},
			},
		}
		local r4 = Verify.execute(
			withPolicy(PLAN, { retry = { maxAttempts = 2, on = { "faulted" } } }),
			h4,
			{ batchCount = 4 }
		)
		assert(
			hasFact(r4, "attempt-disagreement")
				and statusOf(r4.report, "execution:attempt-disagreement:batch-1") == "failed"
		)
		expect(factDetail(r4, "attempt-disagreement")):toContain "alpha/one::alpha one"
		assert(
			r4.attempts[1].produced
				and not r4.attempts[1].adopted
				and r4.attempts[1].verdictDigest ~= r4.attempts[2].verdictDigest
		)
	end)

	it("handles executable, missing, duplicate, undecodable and raising batch outcomes", function()
		local metaHost, invoked = Host.create { units = UNITS }, false
		local baseRun = metaHost.runBatch
		local function reject()
			invoked = true
			error "batch outcome metamethod must not run"
		end
		metaHost.runBatch = function(batch): Verify.BatchOutcome
			return setmetatable(baseRun(batch), { __index = reject, __iter = reject })
		end
		local meta = Verify.execute(PLAN, metaHost, { batchCount = 1 })
		assert(meta.attempts[1].status == "faulted" and meta.report.failed == 4 and not invoked)
		expect(meta.attempts[1].detail):toContain "plain batch outcome"

		local dropped = Verify.execute(
			PLAN,
			Host.create { units = UNITS, maxParallelBatches = 4, dropped = { "batch-2" } },
			{ batchCount = 4, parallel = 4 }
		)
		assert(hasFact(dropped, "missing-batch-outcome") and dropped.report.failed == 1 and dropped.report.passed == 3)

		local dup = Verify.execute(
			PLAN,
			Host.create { units = UNITS, maxParallelBatches = 4, duplicated = { "batch-3" } },
			{ batchCount = 4, parallel = 4 }
		)
		assert(hasFact(dup, "duplicate-batch-outcome") and dup.report.passed == 4 and dup.report.total == 4)

		local badPayload = Verify.execute(
			PLAN,
			Host.create {
				units = UNITS,
				faults = { { batch = "batch-1", status = RETURNED, report = { schemaVersion = 99 } } },
			},
			{ batchCount = 2 }
		)
		assert(badPayload.attempts[1].status == "faulted" and badPayload.report.failed == 2)
		expect(tostring(badPayload.attempts[1].detail)):toContain "undecodable batch report"

		local exploding: Verify.Host = Host.create { units = UNITS }
		exploding.runBatch = function(): Verify.BatchOutcome
			error("the host exploded", 0)
		end
		local boom = Verify.execute(PLAN, exploding, { batchCount = 1 })
		assert(boom.attempts[1].status == "faulted" and boom.report.failed == 4)
		expect(tostring(boom.attempts[1].detail)):toContain "the host exploded"
	end)
end)

describe("deadlines, cancellation, fail-fast, owned resources and selection accounting", function()
	it("handles run deadlines, cancellation, fail-fast and empty plans", function()
		local dlHost = Host.create { units = UNITS }
		local dl = Verify.execute(withPolicy(PLAN, { runDeadlineSeconds = 0.000001 }), dlHost, { batchCount = 4 })
		assert(#dlHost.dispatched == 0 and hasFact(dl, "run-deadline-exceeded") and dl.report.timedOut == 4)

		local cHost = Host.create { units = UNITS, cancelAfter = 2 }
		local canc = Verify.execute(PLAN, cHost, { batchCount = 4 })
		assert(
			#cHost.dispatched == 2
				and hasFact(canc, "cancelled")
				and canc.report.passed == 3
				and canc.report.cancelled == 1
		)
		expect(statusOf(canc.report, "unit:gamma/one:not-dispatched")):toEqual "cancelled"

		local failUnits = table.clone(UNITS)
		failUnits["alpha/one"] = failing "alpha one"
		local ffHost = Host.create { units = failUnits }
		local ff = Verify.execute(withPolicy(PLAN, { failFast = true }), ffHost, { batchCount = 4, parallel = 1 })
		assert(
			#ffHost.dispatched == 1
				and hasFact(ff, "fail-fast-stopped")
				and ff.report.failed == 1
				and ff.report.passed == 1
				and ff.report.skipped == 2
		)
		expect(statusOf(ff.report, "unit:beta/one:not-dispatched")):toEqual "skipped"

		local parFf = Verify.execute(
			withPolicy(PLAN, { failFast = true }),
			Host.create { units = UNITS, maxParallelBatches = 4 },
			{ batchCount = 4, parallel = 4 }
		)
		assert(hasFact(parFf, "fail-fast-granularity") and parFf.report.passed == 4)

		local emptyPlan: Verify.PlanDraft = { id = "empty", units = {} }
		local empty = Verify.execute(emptyPlan, Host.create { units = {} })
		assert(hasFact(empty, "no-cases") and statusOf(empty.report, "execution:no-cases:empty") == "failed")
	end)

	it("releases owned resources LIFO on pass and fail, accounts selections and validates missingCaseIds", function()
		local released: { string }, failedReleased = {}, false
		local h = Verify.createHarness { now = frozen }
		h:case("owns three shapes", function(ctx)
			ctx:own(function()
				table.insert(released, "function")
			end)
			ctx:own {
				dispose = function(_self: {})
					table.insert(released, "dispose")
				end,
			}
			ctx:own {
				destroy = function(_self: {})
					table.insert(released, "destroy")
				end,
			}
		end)
		h:case("fails after owning", function(ctx)
			ctx:own(function()
				failedReleased = true
			end)
			ctx:expect(1):toBe(2)
		end)
		local rep = h:run { executor = "test" }
		assert(rep.passed == 1 and rep.failed == 1 and failedReleased)
		expect(released):toEqual { "destroy", "dispose", "function" }

		local catalogueDraft: Verify.PlanDraft = {
			id = "catalogue",
			units = {
				{ id = "unit/a", locator = "a.luau", tags = { "unit" } },
				{ id = "unit/b", locator = "b.luau", tags = { "unit" } },
				{ id = "e2e/c", locator = "c.luau", tags = { "e2e" }, requires = { "player" } },
			},
		}
		local plan = Plan.validate(catalogueDraft)
		local units: { [string]: Host.UnitRun } =
			{ ["unit/a"] = passing "a", ["unit/b"] = passing "b", ["e2e/c"] = passing "c" }
		local acc = Execution.account(
			plan,
			Verify.execute(
				plan,
				Host.create { units = units, capabilities = { "in-memory" } },
				{ selection = { tags = { "unit" } } }
			)
		)
		expect(acc.ran):toEqual { "unit/a", "unit/b" }
		expect(acc.unsupported):toEqual { ["e2e/c"] = { "player" } }
		expect(acc.notRun):toEqual {}
		expect(acc.complete):toEqual(false)
		local nar = Execution.account(
			plan,
			Verify.execute(
				plan,
				Host.create { units = units, capabilities = { "in-memory", "player" } },
				{ selection = { ids = { "unit/a" } } }
			)
		)
		expect(nar.ran):toEqual { "unit/a" }
		expect(nar.notRun):toEqual { "unit/b", "e2e/c" }

		local selected = { "c", "b", "a" }
		expect(Verify.missingCaseIds(selected, { { id = "b" } })):toEqual { "c", "a" }
		expect(Verify.missingCaseIds(selected, { { id = "a" }, { id = "c" }, { id = "b" } })):toEqual {}
		expect(Verify.missingCaseIds({}, {})):toEqual {}
		assert(not pcall(Verify.missingCaseIds, { "a", "a" }, {}))
		assert(not pcall(Verify.missingCaseIds, { "a" }, { { id = "b" } }))
		assert(not pcall(Verify.missingCaseIds, { "a" }, { { id = "a" }, { id = "a" } }))
	end)
end)

return nil
