--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Lute = require "../src/lute"
local F = require "./lib/place-fixture"
local D = require "../src/roblox/datatypes"
local E = require "../src/roblox/environment"
local Frames = require "../src/roblox/datatypes/cframe"
local Vectors = require "../src/roblox/datatypes/vector"
type Instance = E.Instance
type Vector = D.Vector3Value
local V, CF, cast, overlap, close = D.Vector3, D.CFrame, F.cast, F.overlap, F.near
local refused = F.refused

for _, method in
	{
		"Raycast",
		"Blockcast",
		"Spherecast",
		"Shapecast",
		"GetPartBoundsInBox",
		"GetPartBoundsInRadius",
		"GetPartsInPart",
	}
do
	it(method .. " respects collision groups and isolates nested WorldModels", function()
		local engine = Lute.fixture.bridge().placeEngine()
		local world = engine.service "Workspace"
		local physics = engine.service "PhysicsService"
		local register = engine.environment.method(physics, "RegisterCollisionGroup")
		local set = engine.environment.method(physics, "CollisionGroupSetCollidable")
		register(physics, "Sensor")
		register(physics, "Hidden")
		set(physics, "Sensor", "Hidden", false)
		local target = engine.newInstance "Part"
		target.CFrame, target.Size, target.CollisionGroup, target.Parent = CF.identity, V.one * 2, "Hidden", world
		local source = engine.newInstance "Part"
		source.CFrame, source.Size, source.Parent = CF.new(0, 10, 0), V.one, world
		local model = engine.newInstance "WorldModel"
		model.Parent = world
		local nested = engine.newInstance "Part"
		nested.CFrame, nested.Size, nested.Parent = CF.new(0, 5, 0), V.one * 2, model
		local rayParams, overlapParams = D.RaycastParams.new(), D.OverlapParams.new()
		rayParams.CollisionGroup, overlapParams.CollisionGroup = "Sensor", "Sensor"
		rayParams.ExcludeInstances, overlapParams.ExcludeInstances = { source }, { source }
		local function query(): number
			local direction = V.new(0, -20, 0)
			if method == "Raycast" then
				return if cast(engine.environment, world, "Raycast")(world, V.new(0, 10, 0), direction, rayParams)
					then 1
					else 0
			elseif method == "Blockcast" then
				return if cast(engine.environment, world, "Blockcast")(
						world,
						CF.new(0, 10, 0),
						V.one,
						direction,
						rayParams
					)
					then 1
					else 0
			elseif method == "Spherecast" then
				return if cast(engine.environment, world, "Spherecast")(
						world,
						V.new(0, 10, 0),
						1,
						direction,
						rayParams
					)
					then 1
					else 0
			elseif method == "Shapecast" then
				return if cast(engine.environment, world, "Shapecast")(world, source, direction, rayParams)
					then 1
					else 0
			elseif method == "GetPartBoundsInBox" then
				return #overlap(engine.environment, world, "GetPartBoundsInBox")(
					world,
					CF.identity,
					V.one,
					overlapParams
				)
			elseif method == "GetPartBoundsInRadius" then
				return #overlap(engine.environment, world, "GetPartBoundsInRadius")(world, V.zero, 1, overlapParams)
			end
			source.CFrame = CF.identity
			return #overlap(engine.environment, world, "GetPartsInPart")(world, source, overlapParams)
		end
		expect(query()):toBe(0)
		set(physics, "Hidden", "Sensor", true)
		expect(query()):toBe(1)
		set(physics, "Sensor", "Hidden", false)
		rayParams.BruteForceAllSlow, overlapParams.BruteForceAllSlow = true, true
		expect(query()):toBe(1)
		rayParams.BruteForceAllSlow, overlapParams.BruteForceAllSlow = false, false
		rayParams.CollisionGroup, overlapParams.CollisionGroup = "Unregistered", "Unregistered"
		expect(query()):toBe(1)
		local nestedRay = cast(engine.environment, model, "Raycast")
		expect(assert(nestedRay(model, V.new(0, 10, 0), V.new(0, -20, 0))).Instance):toBe(nested)
		local independent = Lute.fixture.bridge().placeEngine()
		local otherPhysics = independent.service "PhysicsService"
		expect(independent.environment.method(otherPhysics, "IsCollisionGroupRegistered")(otherPhysics, "Hidden")):toBe(
			false
		)
	end)
end

for _, method in { "Raycast", "Blockcast", "Spherecast", "Shapecast" } do
	describe(method, function()
		local function fixture()
			local engine = Lute.fixture.bridge().placeEngine()
			local world = engine.service "Workspace"
			local folder = engine.newInstance "Folder"
			folder.Parent = world
			local target = engine.newInstance "Part"
			target.Size, target.CFrame, target.Parent = V.new(10, 2, 10), CF.new(0, 0, 0), folder
			local source = engine.newInstance "Part"
			source.Size, source.CFrame, source.Parent = V.new(2, 2, 2), CF.new(0, 10, 0), world
			local function query(params: D.RaycastParamsValue?, direction: Vector?): F.Hit?
				local d = direction or V.new(0, -20, 0)
				if method == "Raycast" then
					return cast(engine.environment, world, "Raycast")(
						world,
						Frames.expect(source.CFrame, 1).Position,
						d,
						params
					)
				elseif method == "Blockcast" then
					return cast(engine.environment, world, "Blockcast")(
						world,
						Frames.expect(source.CFrame, 1),
						Vectors.expect3(source.Size, 1),
						d,
						params
					)
				elseif method == "Spherecast" then
					return cast(engine.environment, world, "Spherecast")(
						world,
						Frames.expect(source.CFrame, 1).Position,
						1,
						d,
						params
					)
				end
				return cast(engine.environment, world, "Shapecast")(world, source, d, params)
			end
			local params = D.RaycastParams.new()
			params.ExcludeInstances = { source }
			return engine, world, target, source, folder, query, params
		end
		it("returns nearest rotated surface geometry and material without moving the source", function()
			local engine, _, target, source, _, query, params = fixture()
			target.CFrame = CF.Angles(0, 0, math.pi / 6)
			target.Material = engine.datatypes.Enum.Material.Wood
			local hit = assert(query(params))
			expect(hit.Instance):toBe(target)
			expect(engine.typeName(hit)):toBe "RaycastResult"
			expect(hit.Material):toBe(target.Material)
			expect((hit.Normal - V.new(-0.5, math.sqrt(3) / 2, 0)).Magnitude < 0.0001):toBe(true)
			local expected = if method == "Raycast"
				then 10 - 2 / math.sqrt(3)
				elseif method == "Spherecast" then 10 - 4 / math.sqrt(3)
				else 10 - (2 + 1 + math.sqrt(3)) / math.sqrt(3)
			close(hit.Distance, expected)
			close(Frames.expect(target.CFrame, 1):PointToObjectSpace(hit.Position).Y, 1)
			expect(source.CFrame):toEqual(CF.new(0, 10, 0))
		end)
		it("honors descendant filters, empty inclusion, exclusions, and query flags", function()
			local engine, _, target, _, folder, query, params = fixture()
			params.FilterType = engine.datatypes.Enum.RaycastFilterType.Include
			params.FilterDescendantsInstances = { folder }
			expect(assert(query(params)).Instance):toBe(target)
			params.IncludeInstances = {}
			expect(query(params)):toBe(nil)
			params.IncludeInstances = { folder }
			params.ExcludeInstances = { target }
			expect(query(params)):toBe(nil)
			params.ExcludeInstances = nil
			target.CanCollide, target.CanQuery, target.CanTouch = false, true, false
			expect(assert(query(params)).Instance):toBe(target)
			params.RespectCanCollide = true
			expect(query(params)):toBe(nil)
			params.RespectCanCollide = false
			target.CanQuery = false
			expect(query(params)):toBe(nil)
			target.CanCollide = true
			expect(assert(query(params)).Instance):toBe(target)
			params.BruteForceAllSlow = true
			target.CanCollide = false
			expect(assert(query(params)).Instance):toBe(target)
		end)
		it("misses short, zero and outward sweeps and skips initial intersections", function()
			local _, _, _, source, _, query, params = fixture()
			expect(query(params, V.zero)):toBe(nil)
			expect(query(params, V.new(0, -2, 0))):toBe(nil)
			expect(query(params, V.new(0, 20, 0))):toBe(nil)
			source.CFrame = CF.identity
			expect(query(params)):toBe(nil)
		end)
		it("refuses unsupported content, expansion and excessive distance", function()
			local _, _, target, _, _, query, params = fixture()
			target.Shape = D.Enum.PartType.Ball
			refused(function()
				query(params)
			end, "unsupported_content")
			target.Shape = D.Enum.PartType.Block
			params.Margin = 0.1
			refused(function()
				query(params)
			end, "unsupported")
			params.Margin, params.SizeGradient = 0, 0.5
			refused(function()
				query(params)
			end, "unsupported")
			params.SizeGradient = 0
			refused(function()
				query(params, V.new(0, -20000, 0))
			end, "maximum distance")
			refused(function()
				query(params, V.new(0, math.sqrt(-1), 0))
			end, "finite")
		end)
	end)
end

for _, method in { "GetPartBoundsInBox", "GetPartBoundsInRadius", "GetPartsInPart" } do
	describe(method, function()
		local function fixture()
			local engine = Lute.fixture.bridge().placeEngine()
			local world = engine.service "Workspace"
			local source = engine.newInstance "Part"
			source.Size, source.CFrame, source.Parent = V.new(4, 4, 4), CF.identity, world
			local folder = engine.newInstance "Folder"
			folder.Parent = world
			local target = engine.newInstance "Part"
			target.Size, target.CFrame, target.Parent =
				V.new(8, 1, 1), CF.new(4, 0, 0) * CF.Angles(0, 0, math.pi / 2), folder
			local function query(params: D.OverlapParamsValue?): { Instance }
				if method == "GetPartBoundsInBox" then
					return overlap(engine.environment, world, "GetPartBoundsInBox")(
						world,
						Frames.expect(source.CFrame, 1),
						Vectors.expect3(source.Size, 1),
						params
					)
				elseif method == "GetPartBoundsInRadius" then
					return overlap(engine.environment, world, "GetPartBoundsInRadius")(
						world,
						Frames.expect(source.CFrame, 1).Position,
						2,
						params
					)
				end
				return overlap(engine.environment, world, "GetPartsInPart")(world, source, params)
			end
			local params = D.OverlapParams.new()
			params.ExcludeInstances = { source }
			return engine, world, source, target, folder, query, params
		end
		it("uses rotated target bounds rather than enclosing world axes and finds later movement", function()
			local _, _, _, target, _, query, params = fixture()
			expect(#query(params)):toBe(0)
			target.CFrame = CF.new(4, 0, 0)
			expect(query(params)):toEqual { target }
			target:Destroy()
			expect(#query(params)):toBe(0)
		end)
		it("honors descendant filters and CanQuery CanCollide CanTouch", function()
			local _, _, _, target, folder, query, params = fixture()
			target.CFrame = CF.identity
			params.FilterType, params.FilterDescendantsInstances = D.Enum.RaycastFilterType.Include, { folder }
			expect(query(params)):toEqual { target }
			params.IncludeInstances = {}
			expect(#query(params)):toBe(0)
			params.IncludeInstances = { folder }
			params.ExcludeInstances = { target }
			expect(#query(params)):toBe(0)
			params.ExcludeInstances = nil
			target.CanTouch, target.CanCollide, target.CanQuery = false, false, true
			expect(query(params)):toEqual { target }
			params.RespectCanCollide = true
			expect(#query(params)):toBe(0)
			params.RespectCanCollide = false
			target.CanQuery = false
			expect(#query(params)):toBe(0)
			target.CanCollide = true
			expect(query(params)):toEqual { target }
			target.CanCollide, params.BruteForceAllSlow = false, true
			expect(query(params)):toEqual { target }
		end)
		it("limits matching results, zero means unlimited, and excludes its source", function()
			local engine, _, _, target, folder, query, params = fixture()
			target.CFrame = CF.identity
			local second = engine.newInstance "Part"
			second.Size, second.CFrame, second.Parent = V.one, CF.identity, folder
			expect(#query(params)):toBe(2)
			params.MaxParts = 1
			expect(#query(params)):toBe(1)
			params.MaxParts = 0
			expect(#query(params)):toBe(2)
		end)
		it("refuses unsupported tolerance and invalid limits", function()
			local _, _, _, _, _, query, params = fixture()
			params.Tolerance = 0.01
			refused(function()
				query(params)
			end, "unsupported")
			params.Tolerance, params.MaxParts = 0, -1
			refused(function()
				query(params)
			end, "MaxParts")
		end)
	end)
end

return nil
