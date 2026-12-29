--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect = Test.describe, Test.it, Test.expect
local F = require "./lib/place-fixture"
local Q = require "./lib/query-world"
local D = require "../src/roblox/datatypes"
local E = require "../src/roblox/environment"
local Frames = require "../src/roblox/datatypes/cframe"
local Vectors = require "../src/roblox/datatypes/vector"
local V, CF, close, throws = D.Vector3, D.CFrame, F.near, Brief.throws

local function probe(source: E.Instance, radius: number, direction: D.Vector3Value?): Q.Probe
	return {
		source = source,
		frame = Frames.expect(source.CFrame, 1),
		size = Vectors.expect3(source.Size, 1),
		radius = radius,
		direction = direction,
	}
end

for _, method in Q.METHODS do
	it(method .. " respects collision groups and isolates nested WorldModels", function()
		local w = Q.open()
		local set = w.registerGroups()
		local target = w.part(V.one * 2)
		target.CollisionGroup = "Hidden"
		local source = w.part(V.one, CF.new(0, 10, 0))
		local model = w.engine.newInstance "WorldModel"
		model.Parent = w.world
		local nested = w.part(V.one * 2, CF.new(0, 5, 0), model)
		local params = if Q.isCast(method) then D.RaycastParams.new() else D.OverlapParams.new()
		params.CollisionGroup, params.ExcludeInstances = "Sensor", { source }
		local shape = probe(source, 1, V.new(0, -20, 0))
		if not Q.isCast(method) then
			shape.frame = CF.identity
		end
		local function query(): number
			if Q.isCast(method) then
				return if w.cast(method, Q.arguments(method, shape, params)) then 1 else 0
			elseif method == "GetPartsInPart" then
				source.CFrame = CF.identity
			end
			return #w.overlap(method, Q.arguments(method, shape, params))
		end
		expect(query()):toBe(0)
		set("Hidden", "Sensor", true)
		expect(query()):toBe(1)
		set("Sensor", "Hidden", false)
		params.BruteForceAllSlow = true
		expect(query()):toBe(1)
		params.BruteForceAllSlow, params.CollisionGroup = false, "Unregistered"
		expect(query()):toBe(1)
		local nestedRay = F.cast(w.env, model, "Raycast")
		expect(assert(nestedRay(model, V.new(0, 10, 0), V.new(0, -20, 0))).Instance):toBe(nested)
		local independent = Q.open()
		local physics = independent.engine.service "PhysicsService"
		expect(independent.env.method(physics, "IsCollisionGroupRegistered")(physics, "Hidden")):toBe(false)
	end)
end

for _, method in Q.CASTS do
	describe(method, function()
		local function fixture()
			local w = Q.open()
			local folder = w.engine.newInstance "Folder"
			folder.Parent = w.world
			local target = w.part(V.new(10, 2, 10), CF.new(0, 0, 0), folder)
			local source = w.part(V.new(2, 2, 2), CF.new(0, 10, 0))
			local function query(params: D.RaycastParamsValue?, direction: D.Vector3Value?): F.Hit?
				return w.cast(method, Q.arguments(method, probe(source, 1, direction or V.new(0, -20, 0)), params))
			end
			local params = D.RaycastParams.new()
			params.ExcludeInstances = { source }
			return target, source, folder, query, params, w.engine
		end
		it("returns nearest rotated surface geometry and material without moving the source", function()
			local target, source, _, query, params, engine = fixture()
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
			local target, _, folder, query, params, engine = fixture()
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
			local _, source, _, query, params = fixture()
			expect(query(params, V.zero)):toBe(nil)
			expect(query(params, V.new(0, -2, 0))):toBe(nil)
			expect(query(params, V.new(0, 20, 0))):toBe(nil)
			source.CFrame = CF.identity
			expect(query(params)):toBe(nil)
		end)
		it("refuses unsupported content, expansion and excessive distance", function()
			local target, _, _, query, params = fixture()
			target.Shape = D.Enum.PartType.Ball
			throws("unsupported_content", query, params, nil)
			target.Shape = D.Enum.PartType.Block
			params.Margin = 0.1
			throws("unsupported", query, params, nil)
			params.Margin, params.SizeGradient = 0, 0.5
			throws("unsupported", query, params, nil)
			params.SizeGradient = 0
			throws("maximum distance", query, params, V.new(0, -20000, 0))
			throws("finite", query, params, V.new(0, math.sqrt(-1), 0))
		end)
	end)
end

for _, method in Q.OVERLAPS do
	describe(method, function()
		local function fixture()
			local w = Q.open()
			local source = w.part(V.new(4, 4, 4))
			local folder = w.engine.newInstance "Folder"
			folder.Parent = w.world
			local target = w.part(V.new(8, 1, 1), CF.new(4, 0, 0) * CF.Angles(0, 0, math.pi / 2), folder)
			local function query(params: D.OverlapParamsValue?): { E.Instance }
				return w.overlap(method, Q.arguments(method, probe(source, 2), params))
			end
			local params = D.OverlapParams.new()
			params.ExcludeInstances = { source }
			return target, folder, query, params, w
		end
		it("uses rotated target bounds rather than enclosing world axes and finds later movement", function()
			local target, _, query, params = fixture()
			expect(#query(params)):toBe(0)
			target.CFrame = CF.new(4, 0, 0)
			expect(query(params)):toEqual { target }
			target:Destroy()
			expect(#query(params)):toBe(0)
		end)
		it("honors descendant filters and CanQuery CanCollide CanTouch", function()
			local target, folder, query, params = fixture()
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
			local target, folder, query, params, w = fixture()
			target.CFrame = CF.identity
			w.part(V.one, CF.identity, folder)
			expect(#query(params)):toBe(2)
			params.MaxParts = 1
			expect(#query(params)):toBe(1)
			params.MaxParts = 0
			expect(#query(params)):toBe(2)
		end)
		it("refuses unsupported tolerance and invalid limits", function()
			local _, _, query, params = fixture()
			params.Tolerance = 0.01
			throws("unsupported", query, params)
			params.Tolerance, params.MaxParts = 0, -1
			throws("MaxParts", query, params)
		end)
	end)
end

return nil
