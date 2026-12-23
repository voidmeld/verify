--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Bdd = require "../src/bdd"
local Verify = require "../src/core"
local Performance = require "../src/core/performance"

local function noop() end

local function clock()
	local value = 0
	return function(): number
		value += 0.001
		return value
	end
end

local function newHarness(source: string?, prefixIds: boolean?): Verify.Harness
	return Verify.createHarness { now = clock(), source = source, prefixIds = prefixIds }
end

local function run(harness: Verify.Harness, capabilities: { string }?): Verify.Report
	return harness:run { executor = "test", capabilities = capabilities or {}, environment = { revision = "fixture" } }
end

local function push(list: { string }, tag: string): (...unknown) -> ()
	return function()
		table.insert(list, tag)
	end
end

local function failMessage(fn: () -> ()): string
	local ok, thrown: unknown = pcall(fn)
	assert(not ok, "expected failure")
	return tostring(thrown)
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

describe("verify matchers and spy", function()
	it("supports core matchers, deep equality with metatables/cycles, negation and containment", function()
		Verify.expect(4):toBe(4)
		Verify.expect({ a = 1, b = { 2 } }):toEqual { b = { 2 }, a = 1 }
		Verify.expect("portable verification"):toContain "table"
		Verify.expect({ "a", "b" }):toHaveLength(2)
		Verify.expect(1.001):toBeCloseTo(1, 0.01)
		Verify.expect(1.001):toBeNear(1, 0.01)
		Verify.expect(0.1):toBeFloat32(0.1)
		Verify.expect(true):toBeTrueWith "fixture"
		Verify.expect(3):toBeGreaterThanOrEqual(3)
		Verify.expect(3):toBeLessThanOrEqual(3)
		Verify.expect(nil):toBeNil()
		assert(Verify.expect(nil).actual == nil)
		Verify.expect(false):toBeFalsy()
		Verify.expect(0):toBeTruthy()
		Verify.expect(nil).never:toBeOk()
		Verify.expect(false).never:toBeTruthy()
		Verify.expect(noop()):toBeNil()
		Verify.expect("value"):toBeOk()
		Verify.expect(function()
			error "expected marker"
		end):toThrow "marker"
		assert(not pcall(function()
			Verify.expect(1).never:toBe(1)
		end))

		Verify.expect({ marker = true }):toEqual(setmetatable({}, { __index = { marker = true } }))

		local shared = { value = 3 }
		local aliased, copied = { shared, shared }, { { value = 3 }, { value = 3 } }
		Verify.expect(aliased):toEqual(copied)
		Verify.expect(copied):toEqual(aliased)
		Verify.expect({ aliased }):toContain(copied)
		Verify.expect(aliased).never:toEqual { { value = 3 }, { value = 4 } }
		Verify.expect({ { value = 3 }, { value = 4 } }).never:toEqual(aliased)
		local left: { value: number, next: unknown } = { value = 1, next = nil }
		local right: { value: number, next: unknown } = { value = 1, next = nil }
		left.next, right.next = left, right
		Verify.expect(left):toEqual(right)
		right.value = 2
		Verify.expect(left).never:toEqual(right)

		local first, second = Verify.expect(1), Verify.expect(2)
		second.never:toBe(1)
		first.never.toBe(first.never, 2)
		first:toBe(1)
		assert(first.never.never == first and first.never ~= second.never)
		Verify.expect(nil).never:toBeNear(1, 0.5)
		Verify.expect("text").never:toBeFloat32(1)
		Verify.expect(1).never.never:toBe(1)
		assert(not pcall(function()
			Verify.expect(1).never.never:toBe(2)
		end))

		local raises = function()
			error "armor-safe rule rejected"
		end
		Verify.expect("processed 42 rows"):toContain(42)
		Verify.expect(raises):toThrow "armor-safe"
		Verify.expect(raises):toThrowMatching "armor%-safe"
		assert(not pcall(function()
			Verify.expect(raises):toThrow "armor%-safe"
		end))
		assert(not pcall(function()
			Verify.expect(raises):toThrowMatching "^armor"
		end))
		assert(not pcall(function()
			Verify.expect(noop):toThrowMatching "anything"
		end))

		local member, twin = { id = "warder" }, { id = "warder" }
		local col = { member }
		Verify.expect(col):toContain(twin)
		Verify.expect(col):toContainExactly(member)
		assert(not pcall(function()
			Verify.expect(col):toContainExactly(twin)
		end))
		local scalars: { unknown } = { 1, "two", true }
		Verify.expect(scalars):toContain "two"
		Verify.expect(scalars):toContainExactly "two"
		assert(not pcall(function()
			Verify.expect(scalars):toContainExactly "three"
		end))
		Verify.expect("processed 42 rows"):toContainExactly(42)
		Verify.expect("processed 42 rows").never:toContainExactly "43"
		assert(not pcall(function()
			Verify.expect(7):toContainExactly(7)
		end))
	end)

	it("formats diagnostic failure messages accurately without host prefixes", function()
		expect(failMessage(function()
			Verify.expect({ 1 }):toContain(2)
		end)):toContain "deeply equal member"
		expect(failMessage(function()
			Verify.expect({ 1 }):toContainExactly(2)
		end)):toContain "identical member"
		expect(failMessage(function()
			Verify.expect("text"):toContain "absent"
		end)):toContain "substring"

		local f32 = failMessage(function()
			Verify.expect(0.550000011920929):toBeFloat32(0.56)
		end)
		expect(f32):toContain "at float32 precision"
		expect(f32):toContain "0.55000001192092896"
		expect(f32):toContain "0.56000000238418579"
		expect(failMessage(function()
			Verify.expect("0.55"):toBeFloat32(0.55)
		end)):toContain "at float32 precision"
		assert(
			Verify.float32(0.55) == 0.550000011920929
				and Verify.float32(0.55) ~= 0.55
				and Verify.float32(0.25) == 0.25
				and Verify.float32(Verify.float32(0.55)) == Verify.float32(0.55)
		)

		local near = failMessage(function()
			Verify.expect(1.5):toBeNear(1, 0.25)
		end)
		expect(near):toContain "to be near"
		expect(near):toContain "off"
		expect(near):toContain "0.5"
		expect(failMessage(function()
			Verify.expect(nil):toBeNear(1, 0.25)
		end)):toContain "no distance exists"

		expect(failMessage(function()
			Verify.expect(function()
				error "armor-safe rule rejected"
			end):toThrow "shield"
		end)):toContain "armor-safe rule rejected"
		expect(failMessage(function()
			Verify.expect(noop):toThrow()
		end)):toContain "(no error)"
		expect(failMessage(function()
			Verify.expect(function()
				error "armor-safe rule rejected"
			end):toThrowMatching "^shield"
		end)):toContain "armor-safe rule rejected"

		Verify.expect(true):toBeTrueWith "the warder holds the gate"
		local tw = failMessage(function()
			Verify.expect(false):toBeTrueWith "the warder holds the gate"
		end)
		expect(tw):toContain "the warder holds the gate"
		expect(tw):toContain "false"

		expect(failMessage(function()
			Verify.expect(1):toBe(2)
		end)):toEqual "expected to be 2\n     actual: 1"
		expect(failMessage(function()
			Bdd.create(Verify.createHarness { now = os.clock }).expect(1):toBe(2)
		end)):toEqual "expected to be 2\n     actual: 1"
	end)

	it("records spy calls, returns, overrides, resets, errors and independence", function()
		local spy = Verify.spy(function(left: number, right: number): number
			return left + right
		end)
		assert(not spy.called() and spy.callCount() == 0 and spy.lastArgs() == nil and spy.lastReturn() == nil)
		assert(spy.fn(2, 3) == 5 and spy.callCount() == 1 and spy.called() and spy.lastReturn() == 5)
		expect(spy.lastArgs()):toEqual { 2, 3 }
		spy.fn(10, 1)
		assert(spy.callCount() == 2 and spy.calls[2].returnValue == 11)
		expect(spy.calls[1].args):toEqual { 2, 3 }

		local empty = Verify.spy()
		assert(empty.fn("only", "recorded") == nil and empty.callCount() == 1 and empty.lastReturn() == nil)
		expect(empty.lastArgs()):toEqual { "only", "recorded" }

		local dyn = Verify.spy(function(_v: string?): unknown
			return nil
		end)
		dyn.returnValue "fixed"
		assert(dyn.fn() == "fixed" and dyn.fn "ignored" == "fixed")
		dyn.implementation(function(v: string?): string
			return assert(v) .. "!"
		end)
		assert(dyn.fn "loud" == "loud!" and dyn.callCount() == 3)

		local heldSpy = Verify.spy()
		local held = heldSpy.calls
		heldSpy.fn "before"
		expect(#held):toEqual(1)
		heldSpy.reset()
		assert(heldSpy.callCount() == 0 and not heldSpy.called() and rawequal(held, heldSpy.calls))
		heldSpy.fn "after"
		expect(#held):toEqual(1)
		expect(held[1].args):toEqual { "after" }

		local multi = Verify.spy(function(): (string, string)
			return "first", "second"
		end)
		local a, b = multi.fn()
		assert(a == "first" and b == "second" and multi.lastReturn() == "first")

		local failing = Verify.spy(function()
			error "collaborator refused"
		end)
		assert(not pcall(failing.fn) and failing.callCount() == 0)

		local left, right = Verify.spy(), Verify.spy()
		left.fn "a"
		assert(left.callCount() == 1 and right.callCount() == 0)
	end)
end)

describe("selection and report format", function()
	it("selects by source, case name and shard and rejects invalid shards", function()
		local h = newHarness("alpha.luau", false)
		h:case("opens the door", noop)
		h:case("closes the window", noop)
		local byName = h:run { executor = "test", selection = { nameContains = "door" } }
		assert(byName.total == 1 and byName.results[1].name == "opens the door")
		assert(h:run({ executor = "test", selection = { sources = { "alpha.luau" } } }).total == 2)
		assert(
			h:run({ executor = "test", selection = { sources = { "alpha.luau" }, nameContains = "window" } }).total == 1
		)
		local emptySelections: { Verify.Selection } = {
			{ sources = { "beta.luau" } },
			{ nameContains = "garage" },
			{ nameContains = "DOOR" },
			{ nameContains = "the (door" },
		}
		for _, sel in emptySelections do
			expect(h:run({ executor = "test", selection = sel }).total):toEqual(0)
		end

		local sh = newHarness("alpha.luau", false)
		for i = 1, 7 do
			sh:case(`case {i}`, noop)
		end
		local seen: { [string]: number } = {}
		for i = 1, 3 do
			for _, res in sh:run({ executor = "test", selection = { shard = { index = i, count = 3 } } }).results do
				seen[res.name] = (seen[res.name] or 0) + 1
			end
		end
		for i = 1, 7 do
			expect(seen[`case {i}`]):toEqual(1)
		end
		expect(
			sh:run({ executor = "test", selection = { nameContains = "case 1", shard = { index = 1, count = 2 } } }).total
		):toEqual(1)

		local small = newHarness("alpha.luau", false)
		small:case("case 1", noop)
		small:case("case 2", noop)
		for _, shard in
			{ { index = 0, count = 2 }, { index = 3, count = 2 }, { index = 1, count = 0 }, { index = 1.5, count = 2 } }
		do
			expect(function()
				small:run { executor = "test", selection = { shard = shard } }
			end):toThrow()
		end
		local acc = small:run { executor = "test", selection = { shard = { index = 1, count = 2 }, account = true } }
		assert(acc.passed == 1 and acc.skipped == 1 and small:run({ executor = "test" }).passed == 2)
	end)

	it("deeply snapshots measurement metadata and formats measurement lines cleanly", function()
		local h = newHarness()
		local metadata, limitMetadata = { nested = { { value = "before" } } }, { labels = { "before" } }
		h:case("metadata", function(ctx)
			local input: Performance.Input = {
				samples = { 1, 2 },
				unit = "milliseconds",
				context = { environment = "lab", signal = "load", timing = "observed" },
				metadata = metadata,
			}
			local limits: Performance.Limits =
				{ unit = "milliseconds", minimumSamples = 1, measureOnly = true, metadata = limitMetadata }
			ctx:measure("bench", "metadata", input, limits)
			metadata.nested[1].value, limitMetadata.labels[1], input.samples[1] = "after", "after", 999
		end)
		local rep = run(h)
		local m = assert(rep.results[1].evidence).measurements[1]
		assert(rep.passed == 1 and table.isfrozen(m.input) and table.isfrozen(m.limits))
		expect(m.input.samples):toEqual { 1, 2 }
		expect(m.input.metadata):toEqual { nested = { { value = "before" } } }
		expect(m.limits.metadata):toEqual { labels = { "before" } }

		local fmt = newHarness()
		fmt:case("plain", noop)
		fmt:case("timed", function(ctx)
			ctx:measure("bench", "load", {
				samples = { 1, 2, 3, 4 },
				unit = "milliseconds",
				context = { environment = "lab", signal = "load", timing = "observed" },
				percentiles = { 75 },
			}, { unit = "milliseconds", minimumSamples = 1, measureOnly = true })
		end)
		local text, count = Verify.format(run(fmt)), 0
		expect(text):toContain "load [milliseconds] n=4 p50=2 p95=4 p75=3 measured"
		for _, line in string.split(text, "\n") do
			if string.find(line, "n=", 1, true) ~= nil then
				count += 1
			end
		end
		expect(count):toEqual(1)
		local plain = newHarness()
		plain:case("plain", noop)
		expect(Verify.format(run(plain))).never:toContain "n="
	end)
end)

return nil
