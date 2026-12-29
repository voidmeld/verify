--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect

local Q = require "./lib/query-world"
local Queries = require "../src/roblox/spatial-query-fakes"

it("block raycasts preserve rotated hit geometry and reject inside origins", function()
	local w = Q.open()
	local engine, types = w.engine, w.engine.datatypes
	local frame = types.CFrame.new(0, 100, 0) * types.CFrame.Angles(0, 0, math.rad(30))
	local part = w.part(types.Vector3.new(10, 2, 10), frame)
	local origin, down = types.Vector3.new(0, 110, 0), types.Vector3.new(0, -20, 0)
	local hit = assert(w.cast("Raycast", origin, down))
	expect(engine.typeName(hit)):toBe "RaycastResult"
	expect(Queries.expectResult(hit)):toBe(hit)
	expect(pcall(Queries.expectResult, {})):toBe(false)
	expect(hit.Instance):toBe(part)
	expect(math.abs(hit.Distance - 8.845298767089844) < 0.00001):toBe(true)
	expect((hit.Normal - types.Vector3.new(-0.5, math.sqrt(3) / 2, 0)).Magnitude < 0.00001):toBe(true)
	expect((hit.Position - types.Vector3.new(0, 101.15470123291016, 0)).Magnitude < 0.00001):toBe(true)
	expect(w.cast("Raycast", types.Vector3.new(0, 100, 0), down)):toBe(nil)
	expect(w.cast("Raycast", origin, types.Vector3.zero)):toBe(nil)
	expect(w.cast("Raycast", origin, types.Vector3.new(0, -4, 0))):toBe(nil)
end)
it("ray filters select the closest eligible block and refuse unknown collision geometry", function()
	local w = Q.open()
	local engine, types = w.engine, w.engine.datatypes
	local group = engine.newInstance "Folder"
	group.Parent = w.world
	local near = engine.newInstance "Part"
	near.Position, near.Size, near.Parent = types.Vector3.new(0, 5, 0), types.Vector3.new(4, 2, 4), group
	local far = engine.newInstance "Part"
	far.Position, far.Size, far.Parent = types.Vector3.zero, types.Vector3.new(4, 2, 4), w.world
	local origin, down = types.Vector3.new(0, 10, 0), types.Vector3.new(0, -20, 0)
	local params = types.RaycastParams.new()
	local function ray()
		return w.cast("Raycast", origin, down, params)
	end
	expect(assert(ray()).Instance):toBe(near)
	params.FilterDescendantsInstances = { group }
	expect(assert(ray()).Instance):toBe(far)
	params.FilterType = types.Enum.RaycastFilterType.Include
	expect(assert(ray()).Instance):toBe(near)
	params.ExcludeInstances = { near }
	expect(ray()):toBe(nil)
	params.ExcludeInstances = nil
	near.CanCollide, near.CanQuery = false, false
	expect(ray()):toBe(nil)
	near.CanQuery = true
	expect(assert(ray()).Instance):toBe(near)
	params.RespectCanCollide = true
	expect(ray()):toBe(nil)
	params.RespectCanCollide = false
	near.Shape = types.Enum.PartType.Ball
	expect((pcall(ray))):toBe(false)
end)

return nil
