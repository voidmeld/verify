--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Scenario = require "../src/scenario"

local PathWalk = Scenario.pathWalk

type World = {
	time: number,
	here: Scenario.Point3?,
	target: Scenario.Point3?,
	requests: { { from: Scenario.Point3, to: Scenario.Point3 } },
	legs: { Scenario.PathLeg },
	path: (from: Scenario.Point3, to: Scenario.Point3) -> Scenario.PathAnswer,
	leg: (leg: Scenario.PathLeg) -> string,
}

type P = Scenario.Point3
type Answer = Scenario.PathAnswer
type Leg = Scenario.PathLeg

local SPEED = 10

local function at(x: number, z: number, y: number?): Scenario.Point3
	return { X = x, Y = y or 0, Z = z }
end

local function studs(a: Scenario.Point3, b: Scenario.Point3): number
	return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

local function world(target: Scenario.Point3): World
	local self: World
	local start: P? = at(0, 0)
	local goal: P? = target
	self = {
		time = 0,
		here = start,
		target = goal,
		requests = {},
		legs = {},
		path = function(from: P, to: P): Answer
			return { status = "ok", steps = { { point = from }, { point = to } } }
		end,
		leg = function(leg: Leg): string
			self.time += studs(self.here or leg.start, leg.point) / SPEED
			self.here = leg.point
			return "arrived"
		end,
	}
	return self
end

local function walk(self: World, options: Scenario.PathWalkOptions?): Scenario.PathWalkOutcome
	return PathWalk.run({
		now = function()
			return self.time
		end,
		position = function()
			return self.here
		end,
		target = function()
			return self.target
		end,
		path = function(from, to)
			table.insert(self.requests, { from = from, to = to })
			return self.path(from, to)
		end,
		leg = function(leg)
			table.insert(self.legs, leg)
			return 0, self.leg(leg)
		end,
	}, options or { tolerance = 1, maxSeconds = 60 })
end

describe("path walking", function()
	it("walks each step of the path once and passes its action to the leg", function()
		local self = world(at(30, 40))
		self.path = function(from: P, to: P): Answer
			return {
				status = "ok",
				steps = { { point = from }, { point = at(30, 0), action = "Jump" }, { point = to } },
			}
		end
		local outcome = walk(self)
		expect({ outcome.ok, outcome.reason }):toEqual { true, "arrived" }
		expect({ outcome.legs, outcome.requests, outcome.replans }):toEqual { 2, 1, 0 }
		expect({ outcome.planned, outcome.seconds, outcome.remaining }):toEqual { 70, 7, 0 }
		expect({ self.legs[1].action, self.legs[1].final, self.legs[2].final }):toEqual { "Jump", false, true }
		expect(self.legs[2].start):toEqual(at(30, 0))
		expect(self.legs[2].seconds):toBe(57)
	end)

	it("asks for no path when the walker already stands at the target", function()
		local self = world(at(0.5, 0))
		expect(walk(self).ok):toBe(true)
		expect(#self.requests):toBe(0)
		self.target = at(0.5, 0, 20)
		expect(walk(self).legs):toBe(1)
	end)

	it("plans again from where a stalled leg stopped, and gives up after its replans", function()
		local self = world(at(40, 0))
		local base = self.leg
		self.leg = function(leg: Leg): string
			if #self.legs == 1 then
				self.time += 5
				self.here = at(15, 0)
				return "stalled"
			end
			return base(leg)
		end
		local outcome = walk(self)
		expect({ outcome.ok, outcome.replans }):toEqual { true, 1 }
		expect(self.requests[2].from):toEqual(at(15, 0))

		local stuck = world(at(40, 0))
		stuck.leg = function(): string
			stuck.time += 2
			return "stalled"
		end
		local failed = walk(stuck, { tolerance = 1, maxSeconds = 60, maxReplans = 2 })
		expect({ failed.ok, failed.reason, failed.replans, failed.legs }):toEqual { false, "stalled", 2, 3 }
		expect(failed.remaining):toBe(40)
	end)

	it("shortens a request that times out, then walks on toward the target", function()
		local self = world(at(100, 0))
		self.path = function(from: P, to: P): Answer
			self.time += 1
			if studs(from, to) > 30 then
				return { status = "timed_out" }
			end
			return { status = "ok", steps = { { point = to } } }
		end
		local outcome = walk(self)
		expect({ outcome.ok, outcome.reason }):toEqual { true, "arrived" }
		expect(self.requests[1].to):toEqual(at(100, 0))
		expect(self.requests[2].to):toEqual(at(50, 0))
		expect(self.requests[3].to):toEqual(at(25, 0))
		expect(self.legs[1].final):toBe(false)
		expect(self.legs[#self.legs].final):toBe(true)
		expect(outcome.shortened > 1 and outcome.replans == 0):toBe(true)

		local never = world(at(100, 0))
		never.path = function(): Answer
			return { status = "timed_out", detail = "no answer" }
		end
		local failed = walk(never)
		expect({ failed.reason, failed.detail, failed.legs }):toEqual { "path_timed_out", "no answer", 0 }
	end)

	it("stops on the ring around a target, from outside and from inside", function()
		local self = world(at(20, 0))
		local outcome = walk(self, { tolerance = 1, maxSeconds = 60, standoff = 6 })
		expect(outcome.ok):toBe(true)
		expect(self.here):toEqual(at(14, 0))
		local near = world(at(2, 0))
		expect(walk(near, { tolerance = 1, maxSeconds = 60, standoff = 6 }).ok):toBe(true)
		expect(near.here):toEqual(at(-4, 0))
	end)

	it("tries other sides of the target when the near side cannot be reached", function()
		local self = world(at(20, 0))
		self.path = function(_: P, to: P): Answer
			if to.X < 19 then
				return { status = "unreachable", detail = "a wall" }
			end
			return { status = "ok", steps = { { point = to } } }
		end
		local outcome = walk(self, { tolerance = 1, maxSeconds = 60, standoff = 6 })
		expect(outcome.ok):toBe(true)
		expect(outcome.requests):toBe(4)
		local blocked = world(at(20, 0))
		blocked.path = function(): Answer
			return { status = "unreachable", detail = "a wall" }
		end
		local failed = walk(blocked, { tolerance = 1, maxSeconds = 60, standoff = 6 })
		expect({ failed.reason, failed.detail, failed.requests }):toEqual { "unreachable", "a wall", 8 }
		blocked.requests = {}
		expect(walk(blocked, { tolerance = 1, maxSeconds = 60, maxUnreachable = 1 }).requests):toBe(1)
		expect((pcall(walk, blocked, { tolerance = 1, maxSeconds = 60, maxUnreachable = 0 }))):toBe(false)
	end)

	it("walks part of the way when the ground near the target is not loaded yet", function()
		for _, standoff in { 0, 6 } do
			local self = world(at(1000, 0))
			self.path = function(from: P, to: P): Answer
				if studs(from, to) > 130 then
					return { status = "unreachable", detail = "no ground" }
				end
				return { status = "ok", steps = { { point = to } } }
			end
			local outcome = walk(self, { tolerance = 1, maxSeconds = 200, standoff = standoff })
			expect({ outcome.ok, outcome.reason, outcome.replans }):toEqual { true, "arrived", 0 }
			expect(self.here):toEqual(at(1000 - standoff, 0))
			expect(self.legs[1].final):toBe(false)
			expect(self.legs[1].point.X > 120):toBe(true)
			expect(outcome.shortened >= 3):toBe(true)
			expect(outcome.requests < 40):toBe(true)
		end
	end)

	it("says that a target is unreachable when its ground never loads or a wall stays around it", function()
		local function failed(open: number): (Scenario.PathWalkOutcome, World)
			local self = world(at(400, 0))
			self.path = function(_: P, to: P): Answer
				if to.X > open then
					return { status = "unreachable", detail = "no path" }
				end
				return { status = "ok", steps = { { point = to } } }
			end
			local outcome = walk(self, { tolerance = 1, maxSeconds = 600 })
			expect({ outcome.ok, outcome.reason, outcome.detail }):toEqual { false, "unreachable", "no path" }
			return outcome, self
		end
		local enclosed = failed(0)
		expect({ enclosed.legs, enclosed.requests, enclosed.shortened }):toEqual { 0, 6, 5 }
		expect(enclosed.remaining):toBe(400)
		local edge = failed(120)
		expect(edge.legs > 0 and edge.requests < 20):toBe(true)
		expect(edge.remaining >= 280 and edge.remaining < 290):toBe(true)
		local walled, self = failed(399)
		expect({ walled.legs, walled.requests, walled.shortened }):toEqual { 2, 5, 2 }
		expect(self.here):toEqual(at(300, 0))
	end)

	it("plans again for a target that moved, without using up a replan", function()
		local self = world(at(40, 0))
		self.path = function(from: P, to: P): Answer
			return { status = "ok", steps = { { point = at((from.X + to.X) / 2, to.Z / 2) }, { point = to } } }
		end
		local base = self.leg
		self.leg = function(leg: Leg): string
			local reason = base(leg)
			if #self.legs == 1 then
				self.target = at(40, 20)
			end
			return reason
		end
		local outcome = walk(self, { tolerance = 1, maxSeconds = 60, maxReplans = 0 })
		expect({ outcome.ok, outcome.requests, outcome.replans }):toEqual { true, 2, 0 }
		expect(self.here):toEqual(at(40, 20))
	end)

	it("derives the time it may take from the length of the first path", function()
		local self = world(at(100, 0))
		self.leg = function(leg: Leg): string
			self.time += leg.seconds
			self.here = at(60, 0)
			return "timeout"
		end
		local outcome = walk(self, {
			tolerance = 1,
			maxSeconds = 60,
			budget = function(length)
				return length / SPEED * 1.5
			end,
		})
		expect({ outcome.reason, outcome.allowedSeconds, outcome.seconds }):toEqual { "out_of_time", 15, 15 }
		expect(outcome.remaining):toBe(40)
		expect({ outcome.replans, self.legs[1].seconds }):toEqual { 0, 15 }
	end)

	it("says when the walker or the target is gone", function()
		local self = world(at(10, 0))
		self.target = nil
		expect(walk(self).reason):toBe "target_lost"
		self.target, self.here = at(10, 0), nil
		expect(walk(self).reason):toBe "walker_lost"
	end)

	it("counts an answer that moves nobody as a replan instead of asking forever", function()
		local self = world(at(100, 0))
		self.path = function(from: P, to: P): Answer
			if studs(from, to) > 60 then
				return { status = "timed_out" }
			end
			return { status = "ok", steps = { { point = to } } }
		end
		self.leg = function(): string
			return "arrived"
		end
		local outcome = walk(self)
		expect({ outcome.ok, outcome.reason, outcome.replans }):toEqual { false, "stalled", 4 }
	end)

	it("works as the leg of a route", function()
		local self = world(at(0, 0))
		local route = Scenario.route.define {
			{ name = "gate", point = at(20, 0) },
			{ name = "well", point = at(20, 30) },
		}
		local result = Scenario.route.run(route, {
			leg = function(waypoint)
				self.target = waypoint.point
				local outcome = walk(self)
				return outcome.remaining, outcome.reason
			end,
		})
		expect(result.ok):toBe(true)
		expect(self.here):toEqual(at(20, 30))
	end)
end)

return nil
