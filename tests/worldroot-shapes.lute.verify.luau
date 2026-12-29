--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Lute = require "../src/lute"
local F = require "./lib/place-fixture"
local D = require "../src/roblox/datatypes"
local Frames = require "../src/roblox/datatypes/cframe"
local V, CF, cast, overlap, close = D.Vector3, D.CFrame, F.cast, F.overlap, F.near
local refused = F.refused

it("ball volume differs from bounds and casts resolve sphere corners rather than an expanded box", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local world = engine.service "Workspace"
	local target = engine.newInstance "Part"
	target.Size, target.Shape, target.Parent = V.one * 2, D.Enum.PartType.Ball, world
	local origin, direction = V.new(0.9, 5, 0.9), V.new(0, -10, 0)
	expect(cast(engine.environment, world, "Raycast")(world, origin, direction)):toBe(nil)
	local hit = assert(cast(engine.environment, world, "Raycast")(world, V.new(0, 5, 0), direction))
	close(hit.Distance, 4)
	expect(hit.Normal):toEqual(V.yAxis)
	local sphereHit = assert(cast(engine.environment, world, "Spherecast")(world, V.new(0, 5, 0), 1, direction))
	close(sphereHit.Distance, 3)
	local blockHit = assert(cast(engine.environment, world, "Blockcast")(world, CF.new(0, 5, 0), V.one * 2, direction))
	close(blockHit.Distance, 3)
	target.Shape = D.Enum.PartType.Block
	local corner = assert(cast(engine.environment, world, "Spherecast")(world, V.new(1.6, 5, 1.6), 1, direction))
	close(corner.Distance, 4 - math.sqrt(0.28))
	expect((corner.Position - V.new(1, 1, 1)).Magnitude < 0.0001):toBe(true)
	expect(cast(engine.environment, world, "Spherecast")(world, V.new(1.8, 5, 1.8), 1, direction)):toBe(nil)
	local source = engine.newInstance "Part"
	source.Size, source.Shape, source.CFrame, source.Parent = V.one * 2, D.Enum.PartType.Ball, CF.new(0, 5, 0), world
	close(assert(cast(engine.environment, world, "Shapecast")(world, source, direction)).Distance, 3)
	source.CFrame, source.Size = CF.new(1.8, 1.8, 1.8), V.one * 0.2
	target.Shape = D.Enum.PartType.Ball
	expect(#overlap(engine.environment, world, "GetPartsInPart")(world, source)):toBe(0)
	local params = D.OverlapParams.new()
	params.ExcludeInstances = { source }
	expect(
		#overlap(engine.environment, world, "GetPartBoundsInBox")(world, CF.new(0.95, 0.95, 0.95), V.one * 0.1, params)
	):toBe(1)
	expect(#overlap(engine.environment, world, "GetPartBoundsInRadius")(world, V.new(0.95, 0.95, 0.95), 0.1, params)):toBe(
		1
	)
end)

it("rotates the query box and source shape, including oblique box edge contacts", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local world = engine.service "Workspace"
	local target = engine.newInstance "Part"
	target.Size, target.CFrame, target.Parent = V.one * 0.2, CF.new(3, 0, 0), world
	local size = V.new(8, 1, 1)
	expect(#overlap(engine.environment, world, "GetPartBoundsInBox")(world, CF.identity, size)):toBe(1)
	expect(#overlap(engine.environment, world, "GetPartBoundsInBox")(world, CF.Angles(0, 0, math.pi / 2), size)):toBe(0)
	local source = engine.newInstance "Part"
	source.CFrame, source.Size, source.Parent = CF.Angles(0, 0, math.pi / 2), size, world
	expect(#overlap(engine.environment, world, "GetPartsInPart")(world, source)):toBe(0)
	source.CFrame = CF.identity
	expect(#overlap(engine.environment, world, "GetPartsInPart")(world, source)):toBe(1)
	source.CFrame = CF.new(0, 10, 0) * CF.Angles(0, 0, math.pi / 2)
	local params = D.RaycastParams.new()
	params.ExcludeInstances = { source }
	expect(
		cast(engine.environment, world, "Blockcast")(
			world,
			Frames.expect(source.CFrame, 1),
			size,
			V.new(0, -20, 0),
			params
		)
	):toBe(nil)
	expect(cast(engine.environment, world, "Shapecast")(world, source, V.new(0, -20, 0), params)):toBe(nil)
	source.CFrame = CF.new(0, 10, 0)
	expect(assert(cast(engine.environment, world, "Shapecast")(world, source, V.new(0, -20, 0), params)).Instance):toBe(
		target
	)
	target.Size, target.CFrame = V.new(5, 1, 2), CF.Angles(0.2, 0.5, 0.3)
	local result = assert(
		cast(engine.environment, world, "Blockcast")(
			world,
			CF.new(0, 10, 0) * CF.Angles(0.1, 0.7, 0.4),
			V.new(2, 1, 3),
			V.new(0, -20, 0),
			params
		)
	)
	close(result.Normal.Magnitude, 1)
	expect(result.Distance > 0 and result.Distance < 10):toBe(true)
end)

it("cylinder mesh union and terrain proxies use authored bounds and water filtering applies only to terrain", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local world = engine.service "Workspace"
	local origin, direction = V.new(0, 10, 0), V.new(0, -20, 0)
	for _, class in { "Part", "MeshPart", "UnionOperation", "Terrain" } do
		local target = engine.environment.createEngineInstance(class)
		engine.environment.poke(target, "CFrame", CF.identity)
		engine.environment.poke(target, "Size", V.one * 2)
		engine.environment.poke(target, "Material", D.Enum.Material.Water)
		if class == "Part" then
			target.Shape = D.Enum.PartType.Cylinder
		end
		target.Parent = world
		local params = D.RaycastParams.new()
		expect(assert(cast(engine.environment, world, "Raycast")(world, origin, direction, params), class).Instance):toBe(
			target
		)
		params.IgnoreWater = true
		local hit = cast(engine.environment, world, "Raycast")(world, origin, direction, params)
		expect(if hit then hit.Instance else nil):toBe(if class == "Terrain" then nil else target)
		expect(#overlap(engine.environment, world, "GetPartBoundsInRadius")(world, V.zero, 1)):toBe(
			if class == "Terrain" then 0 else 1
		)
		target:Destroy()
	end
end)

it("refuses invalid cast geometry and unsupported source content before returning a miss", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local world = engine.service "Workspace"
	local direction = V.new(0, -20, 0)
	refused(function()
		cast(engine.environment, world, "Blockcast")(world, CF.identity, V.one * 513, direction)
	end, "maximum size")
	refused(function()
		cast(engine.environment, world, "Blockcast")(world, CF.identity, V.new(-1, 1, 1), direction)
	end, "positive")
	refused(function()
		cast(engine.environment, world, "Spherecast")(world, V.zero, 257, direction)
	end, "maximum size")
	refused(function()
		cast(engine.environment, world, "Spherecast")(world, V.zero, -1, direction)
	end, "positive")
	refused(function()
		overlap(engine.environment, world, "GetPartBoundsInRadius")(world, V.zero, -1)
	end, "nonnegative")
	local source = engine.newInstance "WedgePart"
	source.Parent = world
	refused(function()
		cast(engine.environment, world, "Shapecast")(world, source, direction)
	end, "unsupported_content")
	refused(function()
		overlap(engine.environment, world, "GetPartsInPart")(world, source)
	end, "unsupported_content")
	source:Destroy()
	refused(function()
		cast(engine.environment, world, "Shapecast")(world, source, direction)
	end, "live BasePart")
	local part = engine.newInstance "Part"
	refused(function()
		overlap(engine.environment, world, "GetPartsInPart")(world, part)
	end, "same WorldRoot")
	refused(function()
		cast(engine.environment, world, "Shapecast")(world, part, direction, nil, CF.identity)
	end, "unsupported")
end)

it("part overlaps exclude terrain while raycasts refuse unconfigured terrain", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local world = engine.service "Workspace"
	local part = engine.newInstance "Part"
	part.Size, part.Parent = V.one * 2, world
	local terrain = engine.environment.createEngineInstance "Terrain"
	terrain.Parent = world
	refused(function()
		cast(engine.environment, world, "Raycast")(world, V.new(0, 10, 0), V.new(0, -20, 0))
	end, "unsupported_content")
	local params = D.OverlapParams.new()
	params.MaxParts = 1
	expect(overlap(engine.environment, world, "GetPartBoundsInBox")(world, CF.identity, V.one, params)):toEqual { part }
	expect(overlap(engine.environment, world, "GetPartBoundsInRadius")(world, V.zero, 2, params)):toEqual { part }
	local source = engine.newInstance "Part"
	source.Parent = world
	expect(overlap(engine.environment, world, "GetPartsInPart")(world, source, params)):toEqual { part }
	source.Parent = nil
	params.ExcludeInstances = { terrain }
	expect(#overlap(engine.environment, world, "GetPartBoundsInBox")(world, CF.identity, V.one, params)):toBe(1)
end)

it("ball intersections include tangency and exclude inside ray origins", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local world = engine.service "Workspace"
	local target = engine.newInstance "Part"
	target.Shape, target.Size, target.Parent = D.Enum.PartType.Ball, V.one * 2, world
	local tangent = assert(cast(engine.environment, world, "Raycast")(world, V.new(1, 5, 0), V.new(0, -10, 0)))
	close(tangent.Distance, 5)
	expect(tangent.Normal):toEqual(V.xAxis)
	expect(cast(engine.environment, world, "Raycast")(world, V.zero, V.new(0, -10, 0))):toBe(nil)
	local source = engine.newInstance "Part"
	source.Shape, source.Size, source.Parent = D.Enum.PartType.Ball, V.one * 2, world
	source.CFrame = CF.new(2, 0, 0)
	expect(overlap(engine.environment, world, "GetPartsInPart")(world, source)):toEqual { target }
	source.CFrame = CF.new(2.01, 0, 0)
	expect(#overlap(engine.environment, world, "GetPartsInPart")(world, source)):toBe(0)
	local hit = assert(cast(engine.environment, world, "Shapecast")(world, source, V.new(-4, 0, 0)))
	close(hit.Distance, 0.01)
	expect(hit.Normal):toEqual(V.xAxis)
end)

return nil
