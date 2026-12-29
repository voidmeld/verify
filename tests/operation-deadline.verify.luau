--!strict

local Test = require "./harness"

local Answering = require "./lib/answering-host"
local manualClock = require "./lib/manual-clock"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Verify = require "../src/core"
local Experience = require "../src/core/operations"

local ask = Answering.ask

type Fixture = { host: Experience.Host, clock: () -> number, seen: { number } }

local function fixture(silent: { [string]: boolean }): Fixture
	local clock, seen: { number } = manualClock(), {}
	return { host = Answering.host(clock, silent, seen), clock = clock.now, seen = seen }
end

local function run(state: Fixture, body: (Verify.Context) -> (), cleaned: { boolean }?): Verify.Report
	return Verify.runCase({
		id = "deadline",
		name = "per-call deadline",
		requires = { "query:answer" },
		timeoutSeconds = 60,
		run = function(context)
			local released = cleaned
			if released ~= nil then
				context:defer(function()
					table.insert(released, true)
				end)
			end
			body(context)
		end,
	}, state.host)
end

describe("per-call operation deadlines", function()
	it("fails a stuck call as a timeout naming the actor and operation and still cleans up", function()
		local state = fixture { ghost = true }
		local cleaned: { boolean } = {}
		local report = run(state, function(context)
			context:perform("ghost", ask, nil, 2)
			context:expect(false):toBe(true)
		end, cleaned)
		expect(report.timedOut):toBe(1)
		local result = report.results[1]
		expect(result.status):toBe "timed_out"
		local step = result.steps[1]
		expect(step.status):toBe "timed_out"
		expect(step.actor):toBe "ghost"
		expect(step.message or ""):toContain "operation deadline exceeded: ghost query answer"
		expect(#cleaned):toBe(1)
		expect(state.clock() < 5):toBe(true)
		expect(state.seen[1]):toBe(2)
	end)

	it("bounds a call by the case time and leaves a prompt call untouched", function()
		local state = fixture {}
		local report = run(state, function(context)
			expect(context:perform("server", ask, nil, 1000)):toBe(7)
			expect(context:perform("server", ask, nil)):toBe(7)
		end)
		expect(report.passed):toBe(1)
		expect(state.seen[1]):toBe(60)
		expect(state.seen[2]):toBe(60)
	end)

	it("bounds a whole await and names the actor and query", function()
		local state = fixture {}
		local report = run(state, function(context)
			context:await("server", ask, nil, function(value: number): boolean
				return value > 100
			end, 0.5, 3)
		end)
		expect(report.timedOut):toBe(1)
		local steps = report.results[1].steps
		local named = false
		for _, step in steps do
			if string.find(step.message or "", "await deadline exceeded: server answer", 1, true) ~= nil then
				named = true
			end
		end
		expect(named):toBe(true)
		expect(state.clock() < 8):toBe(true)
	end)

	it("refuses a deadline that is not positive and finite", function()
		local state = fixture {}
		local report = run(state, function(context)
			context:perform("server", ask, nil, 0)
		end)
		expect(report.failed):toBe(1)
		local again = run(state, function(context)
			context:await("server", ask, nil, function()
				return true
			end, 0.1, math.huge)
		end)
		expect(again.failed):toBe(1)
	end)
end)

return nil
