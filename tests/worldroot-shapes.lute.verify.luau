--!strict

local Test = require "./harness"
local Brief = require "./brief"
local it, expect = Test.it, Test.expect
local F = require "./lib/place-fixture"
local Q = require "./lib/query-world"
local D = require "../src/roblox/datatypes"
local V, CF, close, throws = D.Vector3, D.CFrame, F.near, Brief.throws

it("ball volume differs from bounds and casts resolve sphere corners rather than an expanded box", function()
	local w = Q.open()
	local cast, overlap = w.cast, w.overlap
	local target = w.part(V.one * 2)
	target.Shape = D.Enum.PartType.Ball
	local origin, direction = V.new(0.9, 5, 0.9), V.new(0, -10, 0)
	expect(cast("Raycast", origin, direction)):toBe(nil)
	local hit = assert(cast("Raycast", V.new(0, 5, 0), direction))
	close(hit.Distance, 4)
	expect(hit.Normal):toEqual(V.yAxis)
	close(assert(cast("Spherecast", V.new(0, 5, 0), 1, direction)).Distance, 3)
	close(assert(cast("Blockcast", CF.new(0, 5, 0), V.one * 2, direction)).Distance, 3)
	target.Shape = D.Enum.PartType.Block
	local corner = assert(cast("Spherecast", V.new(1.6, 5, 1.6), 1, direction))
	close(corner.Distance, 4 - math.sqrt(0.28))
	expect((corner.Position - V.new(1, 1, 1)).Magnitude < 0.0001):toBe(true)
	expect(cast("Spherecast", V.new(1.8, 5, 1.8), 1, direction)):toBe(nil)
	local source = w.part(V.one * 2, CF.new(0, 5, 0))
	source.Shape = D.Enum.PartType.Ball
	close(assert(cast("Shapecast", source, direction)).Distance, 3)
	source.CFrame, source.Size = CF.new(1.8, 1.8, 1.8), V.one * 0.2
	target.Shape = D.Enum.PartType.Ball
	expect(#overlap("GetPartsInPart", source)):toBe(0)
	local params = D.OverlapParams.new()
	params.ExcludeInstances = { source }
	expect(#overlap("GetPartBoundsInBox", CF.new(0.95, 0.95, 0.95), V.one * 0.1, params)):toBe(1)
	expect(#overlap("GetPartBoundsInRadius", V.new(0.95, 0.95, 0.95), 0.1, params)):toBe(1)
end)

it("rotates the query box and source shape, including oblique box edge contacts", function()
	local w = Q.open()
	local cast, overlap = w.cast, w.overlap
	local target = w.part(V.one * 0.2, CF.new(3, 0, 0))
	local size, down, upright = V.new(8, 1, 1), V.new(0, -20, 0), CF.Angles(0, 0, math.pi / 2)
	expect(#overlap("GetPartBoundsInBox", CF.identity, size)):toBe(1)
	expect(#overlap("GetPartBoundsInBox", upright, size)):toBe(0)
	local source = w.part(size, upright)
	expect(#overlap("GetPartsInPart", source)):toBe(0)
	source.CFrame = CF.identity
	expect(#overlap("GetPartsInPart", source)):toBe(1)
	source.CFrame = CF.new(0, 10, 0) * upright
	local params = D.RaycastParams.new()
	params.ExcludeInstances = { source }
	expect(cast("Blockcast", source.CFrame, size, down, params)):toBe(nil)
	expect(cast("Shapecast", source, down, params)):toBe(nil)
	source.CFrame = CF.new(0, 10, 0)
	expect(assert(cast("Shapecast", source, down, params)).Instance):toBe(target)
	target.Size, target.CFrame = V.new(5, 1, 2), CF.Angles(0.2, 0.5, 0.3)
	local oblique = CF.new(0, 10, 0) * CF.Angles(0.1, 0.7, 0.4)
	local result = assert(cast("Blockcast", oblique, V.new(2, 1, 3), down, params))
	close(result.Normal.Magnitude, 1)
	expect(result.Distance > 0 and result.Distance < 10):toBe(true)
end)

it("cylinder mesh union and terrain proxies use authored bounds and water filtering applies only to terrain", function()
	local w = Q.open()
	local env = w.env
	local origin, direction = V.new(0, 10, 0), V.new(0, -20, 0)
	for _, class in { "Part", "MeshPart", "UnionOperation", "Terrain" } do
		local target, terrain = env.createEngineInstance(class), class == "Terrain"
		env.poke(target, "CFrame", CF.identity)
		env.poke(target, "Size", V.one * 2)
		env.poke(target, "Material", D.Enum.Material.Water)
		if class == "Part" then
			target.Shape = D.Enum.PartType.Cylinder
		end
		target.Parent = w.world
		local params = D.RaycastParams.new()
		expect(assert(w.cast("Raycast", origin, direction, params), class).Instance):toBe(target)
		params.IgnoreWater = true
		local hit = w.cast("Raycast", origin, direction, params)
		expect(if hit then hit.Instance else nil):toBe(if terrain then nil else target)
		expect(#w.overlap("GetPartBoundsInRadius", V.zero, 1)):toBe(if terrain then 0 else 1)
		target:Destroy()
	end
end)

it("refuses invalid cast geometry and unsupported source content before returning a miss", function()
	local w = Q.open()
	local cast, overlap = w.cast, w.overlap
	local direction = V.new(0, -20, 0)
	throws("maximum size", cast, "Blockcast", CF.identity, V.one * 513, direction)
	throws("positive", cast, "Blockcast", CF.identity, V.new(-1, 1, 1), direction)
	throws("maximum size", cast, "Spherecast", V.zero, 257, direction)
	throws("positive", cast, "Spherecast", V.zero, -1, direction)
	throws("nonnegative", overlap, "GetPartBoundsInRadius", V.zero, -1)
	local source = w.engine.newInstance "WedgePart"
	source.Parent = w.world
	throws("unsupported_content", cast, "Shapecast", source, direction)
	throws("unsupported_content", overlap, "GetPartsInPart", source)
	source:Destroy()
	throws("live BasePart", cast, "Shapecast", source, direction)
	local part = w.engine.newInstance "Part"
	throws("same WorldRoot", overlap, "GetPartsInPart", part)
	throws("unsupported", cast, "Shapecast", part, direction, nil, CF.identity)
end)

it("part overlaps exclude terrain while raycasts refuse unconfigured terrain", function()
	local w = Q.open()
	local overlap = w.overlap
	local part = w.part(V.one * 2)
	local terrain = w.env.createEngineInstance "Terrain"
	terrain.Parent = w.world
	throws("unsupported_content", w.cast, "Raycast", V.new(0, 10, 0), V.new(0, -20, 0))
	local params = D.OverlapParams.new()
	params.MaxParts = 1
	expect(overlap("GetPartBoundsInBox", CF.identity, V.one, params)):toEqual { part }
	expect(overlap("GetPartBoundsInRadius", V.zero, 2, params)):toEqual { part }
	local source = w.engine.newInstance "Part"
	source.Parent = w.world
	expect(overlap("GetPartsInPart", source, params)):toEqual { part }
	source.Parent = nil
	params.ExcludeInstances = { terrain }
	expect(#overlap("GetPartBoundsInBox", CF.identity, V.one, params)):toBe(1)
end)

it("ball intersections include tangency and exclude inside ray origins", function()
	local w = Q.open()
	local cast, overlap = w.cast, w.overlap
	local target = w.part(V.one * 2)
	target.Shape = D.Enum.PartType.Ball
	local tangent = assert(cast("Raycast", V.new(1, 5, 0), V.new(0, -10, 0)))
	close(tangent.Distance, 5)
	expect(tangent.Normal):toEqual(V.xAxis)
	expect(cast("Raycast", V.zero, V.new(0, -10, 0))):toBe(nil)
	local source = w.part(V.one * 2, CF.new(2, 0, 0))
	source.Shape = D.Enum.PartType.Ball
	expect(overlap("GetPartsInPart", source)):toEqual { target }
	source.CFrame = CF.new(2.01, 0, 0)
	expect(#overlap("GetPartsInPart", source)):toBe(0)
	local hit = assert(cast("Shapecast", source, V.new(-4, 0, 0)))
	close(hit.Distance, 0.01)
	expect(hit.Normal):toEqual(V.xAxis)
end)

return nil
