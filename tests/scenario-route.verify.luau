--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Scenario = require "../src/scenario"

local Route = Scenario.route

local function line(): Scenario.Route<number>
	return Route.define {
		{ name = "gate", point = 10, checkpoint = "at-gate" },
		{ name = "bridge", point = 25 },
		{ name = "tower", point = 40, checkpoint = "at-tower" },
	}
end

local function walker(speed: number, wall: number?)
	local now, here, heading = 0, 0, 0
	local function contextFor(waypoint: Scenario.Waypoint<number>): Scenario.WalkContext<number, number>
		local target = waypoint.point
		return {
			now = function(): number
				return now
			end,
			wait = function(seconds: number)
				now += seconds
				local limit = wall or math.huge
				here = math.min(here + heading * speed * seconds, limit)
			end,
			sample = function()
				return {
					position = here,
					direction = if target >= here then 1 else -1,
					distance = math.abs(target - here),
				}
			end,
			position = function(): number?
				return here
			end,
			advance = function() end,
			steer = function(direction: number)
				heading = direction
			end,
			retry = function(): boolean
				return true
			end,
			release = function()
				heading = 0
			end,
			continuousSteering = true,
		}
	end
	return contextFor, function(): number
		return here
	end
end

describe("scenario routes", function()
	it("walks each named waypoint through the traversal and holds its checkpoint after arrival", function()
		local contextFor, here = walker(10)
		local held: { string } = {}
		local seen: { string } = {}
		local result = Route.run(line(), {
			leg = Route.traversal(contextFor, { precisionRadius = 3, maxSeconds = 20, tickWait = 0.05, tolerance = 1 }),
			checkpoint = function(name: string, waypoint: Scenario.Waypoint<number>): string
				expect(math.abs(here() - waypoint.point) <= 1):toBe(true)
				table.insert(held, name .. "@" .. waypoint.name)
				return if name == "at-tower" then "timed_out" else "acknowledged"
			end,
			onLeg = function(leg: Scenario.RouteLeg)
				table.insert(seen, leg.name)
			end,
		})
		expect(result.ok):toBe(true)
		expect(result.stoppedAt):toBe(nil)
		expect(seen):toEqual { "gate", "bridge", "tower" }
		expect(held):toEqual { "at-gate@gate", "at-tower@tower" }
		expect({ result.legs[1].held, result.legs[2].held, result.legs[3].held }):toEqual {
			"acknowledged",
			nil,
			"timed_out",
		}
		expect(result.unacknowledged):toEqual { "at-tower" }
		for index, leg in result.legs do
			expect({ leg.index, leg.arrived, leg.reason }):toEqual { index, true, "arrived" }
			expect(leg.distance <= 1):toBe(true)
		end
	end)

	it("stops at the first leg that does not arrive and holds no checkpoint there", function()
		local contextFor = walker(10, 30)
		local held: { string } = {}
		local result = Route.run(line(), {
			leg = Route.traversal(contextFor, { precisionRadius = 3, maxSeconds = 30, tickWait = 0.05, tolerance = 1 }),
			checkpoint = function(name: string): string
				table.insert(held, name)
				return Route.ACKNOWLEDGED
			end,
		})
		expect(result.ok):toBe(false)
		expect({ result.stoppedAt, result.reason }):toEqual { "tower", "stalled" }
		expect(#result.legs):toBe(3)
		expect(result.legs[3].arrived):toBe(false)
		expect(held):toEqual { "at-gate" }
		expect(result.unacknowledged):toEqual {}
	end)

	it("runs a named part of the route and keeps route positions", function()
		local visited: { string } = {}
		local result = Route.run(line(), {
			from = "bridge",
			to = "tower",
			leg = function(waypoint: Scenario.Waypoint<number>, index: number): (number, string)
				table.insert(visited, index .. ":" .. waypoint.name)
				return 0, "destination_reached"
			end,
		})
		expect(result.ok):toBe(true)
		expect(visited):toEqual { "2:bridge", "3:tower" }
		expect(result.legs[1].index):toBe(2)
		local part = Route.slice(line(), nil, "bridge")
		expect({ part[1].name, part[2].name, part[3] }):toEqual { "gate", "bridge", nil }
	end)

	it("refuses ambiguous routes and unknown or reversed bounds", function()
		expect((pcall(function()
			Route.define {}
		end))):toBe(false)
		expect((pcall(function()
			Route.define { { name = "", point = 1 } }
		end))):toBe(false)
		expect((pcall(function()
			Route.define { { name = "a", point = 1 }, { name = "a", point = 2 } }
		end))):toBe(false)
		expect((pcall(function()
			Route.define { { name = "a", point = 1, checkpoint = "x" }, { name = "b", point = 2, checkpoint = "x" } }
		end))):toBe(false)
		expect((pcall(Route.slice, line(), "nowhere", nil))):toBe(false)
		expect((pcall(Route.slice, line(), "tower", "gate"))):toBe(false)
		expect(table.isfrozen(line().waypoints)):toBe(true)
	end)
end)

return nil
