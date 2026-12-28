--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"

local function world(): Roblox.PlaceRuntimeEngine
	return Lute.fixture.bridge().placeEngine()
end

local function slab(engine: Roblox.PlaceRuntimeEngine, y: number, size: number, tilt: number?): Roblox.Instance
	local types = engine.datatypes
	local part = engine.newInstance "Part"
	part.Size = types.Vector3.new(size, 2, size)
	part.CFrame = types.CFrame.new(0, y, 0) * types.CFrame.Angles(0, 0, math.rad(tilt or 0))
	part.Parent = engine.service "Workspace"
	return part
end

describe("ground sampler", function()
	it("reads the height, slope and part under a point", function()
		local engine = world()
		local floor = slab(engine, 10, 40)
		local roof = slab(engine, 30, 10)
		local hit = assert(Roblox.groundSampler(engine).at(0, 0))
		expect(hit.y):toBeNear(31, 1e-4)
		expect(hit.instance):toBe(roof)
		expect(hit.slopeDegrees):toBeNear(0, 1e-3)
		expect(assert(Roblox.groundSampler(engine, { ignore = { roof } }).at(0, 0)).instance):toBe(floor)
		expect(assert(Roblox.groundSampler(engine, { only = { floor } }).at(0, 0)).y):toBeNear(11, 1e-4)
		expect(assert(Roblox.groundSampler(engine, { top = 20 }).at(0, 0)).y):toBeNear(11, 1e-4)
		expect(Roblox.groundSampler(engine, { depth = 100 }).at(0, 0)):toBe(nil)
		expect(Roblox.groundSampler(engine).at(100, 0)):toBe(nil)
	end)

	it("measures a slope", function()
		local engine = world()
		slab(engine, 10, 40, 30)
		expect(assert(Roblox.groundSampler(engine).at(0, 0)).slopeDegrees):toBeNear(30, 1e-3)
	end)

	it("follows terrain and skips water unless asked", function()
		local engine = world()
		local types = engine.datatypes
		local space = engine.service "Workspace"
		local terrain = engine.newInstance("Terrain", true)
		terrain.Parent = space
		local fill = engine.environment.method(terrain, "FillBlock")
		fill(terrain, types.CFrame.new(0, 0, 0), types.Vector3.new(40, 8, 40), types.Enum.Material.Grass)
		fill(terrain, types.CFrame.new(0, 8, 0), types.Vector3.new(40, 8, 40), types.Enum.Material.Water)
		expect(assert(Roblox.groundSampler(engine).at(0, 0)).y):toBeNear(4, 1e-3)
		expect(assert(Roblox.groundSampler(engine, { includeWater = true }).at(0, 0)).y):toBeNear(12, 1e-3)
	end)

	it("surveys an area and lists where the ground is missing", function()
		local engine = world()
		slab(engine, 10, 20)
		slab(engine, 14, 4)
		local survey = Roblox.groundSampler(engine).survey { minX = -20, maxX = 0, minZ = 0, maxZ = 0, step = 5 }
		expect({ survey.samples, #survey.misses, survey.misses[1].x }):toEqual { 5, 2, -20 }
		expect(assert(survey.lowest)):toBeNear(11, 1e-4)
		expect(assert(survey.highest)):toBeNear(15, 1e-4)
		expect(function()
			Roblox.groundSampler(engine).survey { minX = 5, maxX = 0, minZ = 0, maxZ = 0, step = 5 }
		end):toThrow "reversed"
		expect(function()
			Roblox.groundSampler(engine, { ignore = {}, only = {} })
		end):toThrow "not both"
	end)
end)

return nil
