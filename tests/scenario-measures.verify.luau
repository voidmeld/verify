--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Scenario = require "../src/scenario"

local Hud, Camera, Trace = Scenario.hudMeasure, Scenario.cameraClearance, Scenario.frameTrace
local Footing, Roster = Scenario.footingContact, Scenario.rosterAudit

local function rect(x: number, y: number, width: number, height: number): Scenario.ControlRect
	return { x = x, y = y, width = width, height = height }
end

local function point(x: number, y: number, z: number): Scenario.Point3
	return { X = x, Y = y, Z = z }
end

describe("HUD measurements", function()
	it("measures overlap, margin and gap between rectangles", function()
		expect(Hud.overlap(rect(0, 0, 10, 10), rect(6, 8, 10, 10))):toBe(2)
		expect(Hud.overlapArea(rect(0, 0, 10, 10), rect(6, 8, 10, 10))):toBe(8)
		expect(Hud.overlap(rect(0, 0, 10, 10), rect(10, 0, 5, 5))):toBe(0)
		expect(Hud.margin(rect(5, 3, 10, 10), rect(0, 0, 100, 100))):toBe(3)
		expect(Hud.margin(rect(95, 3, 10, 10), rect(0, 0, 100, 100))):toBe(-5)
		expect(Hud.gap(rect(0, 0, 10, 10), rect(18, 2, 5, 5))):toBe(8)
		expect(Hud.truncated("Quest log…", true)):toBe(true)
		expect(Hud.truncated("Quest log", true)):toBe(false)
	end)

	it("reports a layout as series that metric limits can judge", function()
		local reading = Hud.measure {
			screen = rect(0, 0, 200, 100),
			safe = rect(10, 0, 180, 100),
			keepClear = rect(80, 30, 40, 40),
			elements = {
				{ name = "panel", rect = rect(12, 5, 60, 40), textSize = 14, textFits = false },
				{ name = "accept", rect = rect(14, 10, 20, 20), parent = "panel", interactive = true },
				{ name = "cancel", rect = rect(38, 10, 20, 30), parent = "panel", interactive = true },
				{ name = "badge", rect = rect(60, 35, 30, 10) },
				{ name = "edge", rect = rect(185, 5, 10, 10), paints = false },
			},
		}
		expect(reading.outside):toEqual { "edge" }
		expect(reading.truncated):toEqual { "panel" }
		expect(reading.overlaps):toEqual { { first = "panel", second = "badge", value = 10 } }
		expect(reading.closest):toEqual { first = "accept", second = "cancel", value = 4 }
		local summaries = Scenario.metrics.reduceAll(reading.series)
		expect(summaries.touch_target_px.min):toBe(20)
		expect(summaries.hud_keep_clear_px.max):toBe(10)
		expect(Scenario.metrics.judge("touch_gap_px", summaries.touch_gap_px, { min = 8 })):toBe(false)
	end)

	it("skips touch series without touch and refuses ambiguous trees", function()
		local layout: Scenario.HudLayout = {
			screen = rect(0, 0, 10, 10),
			elements = { { name = "a", rect = rect(0, 0, 5, 5), interactive = true } },
		}
		expect(Hud.measure(layout, { touch = false }).series.touch_target_px):toEqual {}
		expect(function()
			Hud.measure {
				screen = rect(0, 0, 10, 10),
				elements = { { name = "a", rect = rect(0, 0, 5, 5) }, { name = "a", rect = rect(0, 0, 5, 5) } },
			}
		end):toThrow "distinct"
		expect(function()
			Hud.measure {
				screen = rect(0, 0, 10, 10),
				elements = {
					{ name = "a", rect = rect(0, 0, 5, 5), parent = "b" },
					{ name = "b", rect = rect(0, 0, 5, 5), parent = "a" },
					{ name = "c", rect = rect(0, 0, 5, 5) },
				},
			}
		end):toThrow "cycle"
	end)
end)

describe("camera clearance", function()
	it("intersects segments with boxes and ellipsoids", function()
		local radii = point(2, 1, 1)
		expect(Camera.insideEllipsoid(point(1.9, 0, 0), radii)):toBe(true)
		expect(Camera.insideEllipsoid(point(0, 1.1, 0), radii)):toBe(false)
		expect(Camera.ellipsoidEntry(point(-4, 0, 0), point(8, 0, 0), radii)):toBeNear(0.25, 1e-9)
		expect(Camera.ellipsoidEntry(point(-4, 2, 0), point(8, 0, 0), radii)):toBe(nil)
		expect(Camera.ellipsoidEntry(point(-4, 0, 0), point(1, 0, 0), radii)):toBe(nil)
		expect(Camera.ellipsoidEntry(point(0, 0, 0), point(8, 0, 0), radii)):toBe(0)
		expect(Camera.boxEntry(point(-4, 0, 0), point(8, 0, 0), radii)):toBeNear(0.25, 1e-9)
		expect(Camera.boxEntry(point(-4, 2, 0), point(8, 0, 0), radii)):toBe(nil)
	end)

	it("measures the hidden share of a subject and names the blockers", function()
		local reading = Camera.sight {
			eye = point(0, 0, 0),
			subject = {
				center = point(0, 0, -10),
				right = point(1, 0, 0),
				up = point(0, 1, 0),
				width = 4,
				height = 6,
			},
			blocker = function(_: Scenario.Point3, to: Scenario.Point3): string?
				return if to.X < -0.01 then "wall" else nil
			end,
		}
		expect({ reading.rays, reading.hidden, reading.share }):toEqual { 25, 10, 0.4 }
		expect(reading.blockers):toEqual { wall = 10 }
	end)

	it("counts abrupt pulls and not slow zooms, focus jumps or scripted cameras", function()
		local tracker = Camera.tracker()
		expect(tracker.push(0, 12, 0, true)):toBe(nil)
		expect(tracker.push(0.1, 6, 0, true)):toEqual { at = 0.1, from = 12, to = 6 }
		expect(tracker.push(0.2, 3, 0, true)):toBe(nil)
		expect(tracker.push(1, 12, 0, true)):toBe(nil)
		expect(tracker.push(1.1, 4, 9, true)):toBe(nil)
		expect(tracker.push(2, 12, 0, true)):toBe(nil)
		expect(tracker.push(2.1, 4, 0, false)):toBe(nil)
		expect(tracker.push(3, 12, 0, true)):toBe(nil)
		expect(tracker.push(3.5, 4, 0, true)):toBe(nil)
		local summary = tracker.summary()
		expect(summary.corrections):toBe(1)
		expect(summary.freeSeconds):toBeNear(3.4, 1e-9)
		expect(function()
			tracker.push(3, 4, 0, true)
		end):toThrow "time order"
	end)
end)

describe("frame traces", function()
	it("leaves out warm and held frames and attributes hitches to a phase", function()
		local calls = 0
		local trace = Trace.new {
			warmFrames = 2,
			snapshot = function(): string
				calls += 1
				return "draws 10"
			end,
		}
		trace.observe(9)
		trace.observe(9)
		trace.observe(0.02)
		trace.observe(5, true)
		trace.phase "fight"
		trace.observe(0.18)
		trace.observe(0.1)
		local report = trace.finish()
		expect({ report.warm, report.held, calls }):toEqual { 2, 1, 1 }
		expect({ report.overall.summary.sampleCount, report.overall.hitches }):toEqual { 3, 1 }
		expect(report.overall.hitchesPerMinute):toBeNear(200, 1e-6)
		expect({ report.phases.route.hitches, report.phases.fight.hitches }):toEqual { 0, 1 }
		local worst = assert(report.worst)
		expect({ worst.phase, worst.detail }):toEqual { "fight", "draws 10" }
		expect(worst.at):toBeNear(0.2, 1e-9)
	end)

	it("reports an empty trace without a rate", function()
		local report = Trace.new().finish()
		expect({ report.overall.summary.sampleCount, report.overall.hitchesPerMinute }):toEqual { 0, 0 }
		expect(report.worst):toBe(nil)
	end)
end)

describe("footing contact", function()
	it("keeps the lowest sole over ground", function()
		local found = Footing.gap("guard", { point(0, 5.4, 0), point(1, 5.1, 0), point(9, 0, 0) }, function(sole)
			return if sole.X < 5 then { y = 5, via = "Floor" } else nil
		end)
		local gap = assert(found)
		expect(gap.gap):toBeNear(0.1, 1e-9)
		expect({ gap.via, gap.x }):toEqual { "Floor", 1 }
		expect(Footing.gap("guard", { point(9, 0, 0) }, function()
			return nil
		end)):toBe(nil)
	end)

	it("takes the median of standing samples and drops a walker", function()
		local rounds: { { Scenario.FootingGap } } = {}
		for index, height in { 0.1, 0.9, 0.2 } do
			rounds[index] = {
				{ id = "still", gap = height, x = 0, z = 0 },
				{ id = "walker", gap = 2, x = index * 5, z = 0 },
			}
		end
		local standing = Footing.standing(rounds)
		expect(#standing):toBe(1)
		expect({ standing[1].id, standing[1].gap }):toEqual { "still", 0.2 }
	end)

	it("judges the absolute gap and fails when nothing was measured", function()
		local gaps: { Scenario.FootingGap } =
			{ { id = "a", gap = 0.1, x = 0, z = 0 }, { id = "b", gap = -0.6, x = 0, z = 0 } }
		local reduced = Footing.reduce(gaps, 0.35, 1)
		expect({ reduced.ok, reduced.summary.over, reduced.worst[1].id }):toEqual { false, 1, "b" }
		expect(Footing.reduce(gaps, 0.7).ok):toBe(true)
		expect(Footing.reduce({}, 0.35).ok):toBe(false)
	end)
end)

describe("roster audit", function()
	it("passes a complete roster and names each defect", function()
		local expected: { Scenario.RosterExpected } =
			{ { id = "smith", content = "smith-1" }, { id = "guard" }, { id = "cook" }, { id = "bard" } }
		local reading = Roster.audit(expected, {
			{ id = "smith", content = "smith-2", embodied = true },
			{ id = "guard", embodied = true, parts = 3, requiredParts = 5, standIns = { "Block" } },
			{ id = "cook", embodied = false },
			{ id = "guard", embodied = true },
			{ id = "ghost", embodied = true },
		})
		local codes: { string } = {}
		for index, finding in reading.findings do
			codes[index] = finding.id .. " " .. finding.code
		end
		expect(codes):toEqual {
			"guard duplicate",
			"ghost unexpected",
			"smith wrong-content",
			"guard parts-missing",
			"guard stand-in",
			"cook not-embodied",
			"bard missing",
		}
		expect(reading.series.roster_embodied):toEqual { 0, 1, 0, 0 }
		expect(reading.series.roster_parts_missing):toEqual { 0, 2 }
		expect(Roster.audit({ { id = "guard" } }, { { id = "guard", embodied = true } }).ok):toBe(true)
		expect(Roster.audit({}, {}).ok):toBe(false)
	end)

	it("waits for a late body and returns the last reading at the deadline", function()
		local now = 0
		local clock: Scenario.Clock = {
			now = function(): number
				return now
			end,
			sleep = function(seconds: number)
				now += seconds
			end,
		}
		local function reading(at: number): () -> Scenario.RosterReading
			return function()
				return Roster.audit({ { id = "guard" } }, { { id = "guard", embodied = now >= at } })
			end
		end
		expect(Roster.settle({ clock = clock, timeoutSeconds = 5 }, reading(2)).ok):toBe(true)
		expect(now):toBe(2)
		expect(Roster.settle({ clock = clock, timeoutSeconds = 5 }, reading(100)).findings[1].code):toBe "not-embodied"
		expect(function()
			Roster.settle({ clock = clock, timeoutSeconds = 1 }, function(): Scenario.RosterReading
				error("the folder is gone", 0)
			end)
		end):toThrow "the folder is gone"
	end)
end)

return nil
