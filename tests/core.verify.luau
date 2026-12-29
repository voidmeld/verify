--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Verify = require "../src/core"
local Kit = require "./lib/core-fixture"
local noop, clock, newHarness, run, failMessage = Kit.noop, Kit.clock, Kit.newHarness, Kit.run, Kit.failMessage

local function push(list: { string }, tag: string): (...unknown) -> ()
	return function()
		table.insert(list, tag)
	end
end

describe("verify core", function()
	it("isolates registries, orders nested hooks/cleanup and recovers from setup and registration failures", function()
		local first, second = newHarness(), newHarness()
		first:case("first", noop)
		second:case("second", noop)
		local r1, r2 = run(first), run(second)
		assert(r1.total == 1 and r1.results[1].name == "first" and r2.total == 1 and r2.results[1].name == "second")

		local harness, order: { string } = newHarness(), {}
		harness:suite("outer", function()
			harness:beforeEach(function(ctx)
				table.insert(order, "outer setup")
				ctx:defer(push(order, "outer cleanup"))
			end)
			harness:afterEach(push(order, "outer teardown"))
			harness:suite("inner", function()
				harness:beforeEach(function(ctx)
					table.insert(order, "inner setup")
					ctx:defer(push(order, "inner cleanup"))
				end)
				harness:afterEach(push(order, "inner teardown"))
				harness:case("case", push(order, "case"))
			end)
		end)
		assert(run(harness).failed == 0)
		expect(order):toEqual {
			"outer setup",
			"inner setup",
			"case",
			"inner teardown",
			"outer teardown",
			"inner cleanup",
			"outer cleanup",
		}

		local fHarness, fOrder: { string } = newHarness(), {}
		fHarness:case("failure", function(ctx)
			ctx:defer(function()
				table.insert(fOrder, "oldest")
				error "oldest failed"
			end)
			ctx:defer(function()
				table.insert(fOrder, "newest")
				error "newest failed"
			end)
			error "case failed"
		end)
		local fRep = run(fHarness)
		local fails = fRep.results[1].failures
		assert(
			fRep.failed == 1
				and #fails == 3
				and fails[1].phase == "case"
				and fails[1].outcome == "failed"
				and fails[2].phase == "cleanup"
				and fails[3].phase == "cleanup"
		)
		expect(fOrder):toEqual { "newest", "oldest" }

		local sHarness, sOrder: { string } = newHarness(), {}
		sHarness:suite("suite", function()
			sHarness:beforeEach(function(ctx)
				ctx:defer(push(sOrder, "cleanup"))
				error "setup failed"
			end)
			sHarness:afterEach(push(sOrder, "teardown"))
			sHarness:case("never runs", push(sOrder, "case"))
		end)
		local sRep = run(sHarness)
		assert(sRep.failed == 1 and sRep.results[1].failures[1].phase == "setup")
		expect(sOrder):toEqual { "teardown", "cleanup" }

		local bHarness = newHarness()
		assert(not pcall(function()
			bHarness:suite("broken", function()
				error "registration failed"
			end)
		end))
		bHarness:case("root case", noop)
		expect(run(bHarness).results[1].path):toEqual {}
	end)

	it("reports capabilities, skips, steps, artifacts, timeouts, cancellations and selection", function()
		local cap = newHarness()
		cap:case("engine observation", {
			requires = { "layout", "engine", "layout" },
			run = function()
				error "must not run"
			end,
		})
		local capRep = run(cap, { "engine" })
		assert(capRep.unsupported == 1 and capRep.failed == 0)
		expect(capRep.results[1].missingCapabilities):toEqual { "layout" }

		local skip = newHarness()
		skip:skip("declared", "fixture unavailable")
		skip:case("runtime", function(ctx)
			ctx:skip "executor declined"
		end)
		local skipRep = run(skip)
		assert(
			skipRep.skipped == 2
				and skipRep.results[1].skipReason == "fixture unavailable"
				and skipRep.results[2].skipReason == "executor declined"
		)

		local rec = newHarness()
		rec:case("receipt", {
			limitations = { "one viewport", "one viewport", "no network" },
			run = function(ctx)
				ctx:step("observe", {
					actor = "server",
					run = function()
						ctx:expect(4):toBeGreaterThan(3)
					end,
				})
				ctx:artifact("trace", "build/trace.json", "application/json")
			end,
		})
		rec:case("step", function(ctx)
			ctx:step("break", function()
				error "step broke"
			end)
		end)
		local recRep = run(rec)
		local r1, r2 = recRep.results[1], recRep.results[2]
		assert(recRep.schemaVersion == 1 and recRep.environment.revision == "fixture" and recRep.failed == 1)
		assert(
			r1.steps[1].status == "passed"
				and r1.steps[1].actor == "server"
				and r1.artifacts[1].reference == "build/trace.json"
		)
		expect(r1.limitations):toEqual { "no network", "one viewport" }
		assert(r2.steps[1].status == "failed")
		expect(r2.steps[1].message):toContain "step broke"

		local sel = newHarness()
		sel:suite("inventory", function()
			sel:case("local", { id = "local", tags = { "fast" }, run = noop })
			sel:case("engine", { id = "engine", tags = { "fast" }, requires = { "engine" }, run = noop })
		end)
		local byId = sel:run { executor = "test", capabilities = { "engine" }, selection = { ids = { "engine" } } }
		local byShape = sel:run {
			executor = "test",
			capabilities = { "engine" },
			selection = { suitePrefixes = { "inventory" }, tags = { "fast" }, capabilities = { "engine" } },
		}
		assert(
			byId.total == 1
				and byId.results[1].id == "engine"
				and byShape.total == 1
				and byShape.results[1].id == "engine"
		)

		local tHarness, trace: { string } = newHarness(), {}
		tHarness:suite("timeout", function()
			tHarness:beforeEach(function(ctx)
				ctx:defer(push(trace, "cleanup"))
			end)
			tHarness:afterEach(push(trace, "teardown"))
			tHarness:case("case", push(trace, "must not run"))
		end)
		local tRep = tHarness:run {
			executor = "controlled",
			invoke = function(phase, cb)
				if phase == "case" then
					return { outcome = "timed_out", error = "10ms deadline" }
				end
				local ok, msg = pcall(cb)
				return if ok then { outcome = "returned" } else { outcome = "failed", error = msg }
			end,
		}
		assert(tRep.timedOut == 1 and tRep.failed == 0 and tRep.results[1].failures[1].outcome == "timed_out")
		expect(trace):toEqual { "teardown", "cleanup" }

		local cHarness = newHarness()
		cHarness:case("case", noop)
		local cRep = cHarness:run {
			executor = "controlled",
			invoke = function()
				return { outcome = "cancelled", error = "operator cancelled" }
			end,
		}
		assert(cRep.cancelled == 1 and cRep.results[1].status == "cancelled")
	end)

	it("validates decoding, rejects executable/contradictory reports, merges and composes shards", function()
		local h = newHarness("suites/alpha.verify.luau", false)
		h:case("one", noop)
		local seen: { string? } = {}
		local report = h:run {
			executor = "worker",
			environment = {},
			selection = {
				predicate = function(subject)
					table.insert(seen, subject.source)
					return true
				end,
			},
		}
		assert(
			report.results[1].id == "one"
				and report.results[1].source == "suites/alpha.verify.luau"
				and Verify.decode(report).total == 1
		)
		expect(seen):toEqual { "suites/alpha.verify.luau" }
		expect(failMessage(function()
			Verify.createHarness { now = clock(), prefixIds = true }
		end)):toContain "cannot prefix ids without a source"

		local future = table.clone(report)
		future.schemaVersion = 2
		local drifted = table.clone(report)
		drifted.passed = 0
		local lying = table.clone(report)
		lying.results = { table.clone(report.results[1]) }
		lying.results[1].failures = { { phase = "case", outcome = "failed", message = "invented" } }
		local unnamedSkip = table.clone(report)
		unnamedSkip.results = { table.clone(report.results[1]) }
		unnamedSkip.results[1].status, unnamedSkip.passed, unnamedSkip.skipped = "skipped", 0, 1
		for _, bad in { future, drifted, lying, unnamedSkip } do
			assert(not pcall(Verify.decode, bad))
		end

		local invoked = false
		local function reject()
			invoked = true
			error "report metamethod must not run"
		end
		local executable = setmetatable(table.clone(report), { __index = reject, __iter = reject })
		local nested = table.clone(report)
		nested.results = { setmetatable(table.clone(report.results[1]), { __index = reject, __iter = reject }) }
		assert(not pcall(Verify.decode, executable) and not pcall(Verify.decode, nested) and not invoked)

		local m1, m2 = newHarness "first", newHarness "second"
		m1:case("one", noop)
		m2:case("two", noop)
		local merged = Verify.merge({
			m1:run { executor = "worker", environment = { shard = "1" } },
			m2:run { executor = "worker", environment = { shard = "2" } },
		}, "aggregate", { run = "fixture" })
		assert(
			merged.total == 2
				and #merged.sources == 2
				and merged.results[1].origin.environment.shard == "1"
				and merged.results[2].origin.environment.shard == "2"
		)

		local sameOrigin: { Verify.Report } = {}
		for i = 1, 5 do
			local sh = newHarness("source" .. i)
			sh:case("case", noop)
			table.insert(sameOrigin, sh:run { executor = "worker", environment = { shard = "1" } })
		end
		local collapsed = Verify.merge(sameOrigin, "aggregate", { run = "fixture" })
		assert(collapsed.total == 5 and #collapsed.sources == 1 and collapsed.sources[1].environment.shard == "1")

		local crashed = Verify.compose({
			{ id = "worker-1", error = "worker exited before writing a report" },
			{ id = "worker-2" },
		}, "aggregate", { run = "fixture" })
		assert(crashed.total == 2 and crashed.failed == 2 and crashed.results[1].id == "shard:worker-1")
		assert(
			crashed.results[1].failures[1].phase == "executor"
				and crashed.results[1].failures[1].message == "worker exited before writing a report"
		)
		expect(crashed.results[2].failures[1].message):toEqual "shard produced no report"

		local badShard = table.clone(report)
		badShard.passed = 99
		local mixed = Verify.compose({
			{ id = "worker-1", report = report },
			{ id = "worker-2", report = badShard },
			{ id = "worker-3", report = "truncated" },
		}, "aggregate", { run = "fixture" })
		assert(
			mixed.total == 3
				and mixed.passed == 1
				and mixed.failed == 2
				and mixed.results[2].id == "shard:worker-2"
				and mixed.results[3].id == "shard:worker-3"
		)
		expect(mixed.results[2].failures[1].message):toContain "undecodable shard payload"

		local function claim(shard: string): Verify.Report
			local ch = newHarness "shared"
			ch:case("contested", noop)
			return ch:run { executor = "worker", environment = { shard = shard } }
		end
		local dup = Verify.compose(
			{ { id = "worker-1", report = claim "1" }, { id = "worker-2", report = claim "2" } },
			"aggregate",
			{ run = "fixture" }
		)
		assert(
			dup.total == 2
				and dup.passed == 1
				and dup.failed == 1
				and dup.results[1].id == "shared::contested"
				and dup.results[1].origin.environment.shard == "1"
		)
		assert(dup.results[2].id == "shard:worker-2:duplicate:shared::contested")
		expect(dup.results[2].failures[1].message):toContain 'kept the copy from shard "worker-1"'

		local synth = Verify.syntheticReport {
			executor = "lute",
			id = "source:engine:load",
			name = "engine",
			status = "skipped",
			skipReason = "requires Roblox DataModel (script/game)",
		}
		assert(
			synth.skipped == 1
				and synth.failed == 0
				and #synth.results[1].failures == 0
				and synth.results[1].skipReason == "requires Roblox DataModel (script/game)"
				and Verify.decode(synth).skipped == 1
		)
		local badSkip: Verify.SyntheticOptions =
			{ executor = "lute", id = "source:engine:load", name = "engine", status = "skipped" }
		local badUnsup: Verify.SyntheticOptions =
			{ executor = "lute", id = "source:engine:load", name = "engine", status = "unsupported" }
		assert(not pcall(Verify.syntheticReport, badSkip) and not pcall(Verify.syntheticReport, badUnsup))
	end)
end)

return nil
