--!strict
local D = require "./datatypes"
local Frames = require "./datatypes/cframe"
local Float = require "./datatypes/float"
local Vectors = require "./datatypes/vector"
local Enums = require "./datatypes/enum"
local Names = require "./datatypes/names"
local Environment = require "./environment-types"
local Geometry = require "./query-geometry"
local Solid = require "./query-solid"
local Terrain = require "./terrain-fakes"
local Index = require "./spatial-query-index"
local Hidden = require "./hidden-state"

type Inst = Environment.Instance
type Vec = D.Vector3Value
type Frame = D.CFrameValue
type Shape = Geometry.Shape
type Filter = D.RaycastParamsValue | D.OverlapParamsValue
type Result = { Instance: Inst, Position: Vec, Normal: Vec, Distance: number, Material: unknown }
type Rules = { groups: { [string]: boolean }, masks: { [string]: { [string]: boolean } } }

local resultKind, results, V = Names.behavior "RaycastResult", Names.weak<<unknown, Result>>(), D.Vector3
local DEF_RAY, DEF_OVL, COLL_CLASSES = D.RaycastParams.new(), D.OverlapParams.new(), { "PhysicsService", "WorldRoot" }
local attachRules = Hidden.registry<<Rules>>("collision groups", function(r: Rules): Rules
	local masks: { [string]: { [string]: boolean } } = {}
	for k, m in r.masks do
		masks[k] = table.clone(m)
	end
	return { groups = table.clone(r.groups), masks = masks }
end)
local function vec(v: Vec): Vec
	assert(D.typeName(v) == "Vector3", "query requires Vector3")
	assert((v.X * 0 + v.Y * 0 + v.Z * 0) == 0, "query values must be finite")
	return v
end
local f32 = Float.f32
local function length(x: number, y: number, z: number): number
	return f32(math.sqrt(x * x + y * y + z * z))
end
local function solidOf(v: Frame): Solid.Solid
	assert(D.typeName(v) == "CFrame", "query requires CFrame")
	local solid = Solid.create(v)
	local a, b, c, d, e, f, g, h, i, j, k, l = table.unpack(solid, 1, 12)
	assert(
		(a * 0 + b * 0 + c * 0 + d * 0 + e * 0 + f * 0 + g * 0 + h * 0 + i * 0 + j * 0 + k * 0 + l * 0) == 0,
		"query values must be finite"
	)
	local cx, cy, cz = f32(g * k - j * h), f32(j * e - d * k), f32(d * h - g * e)
	assert(
		math.abs(length(d, g, j) - 1) < 1e-4
			and math.abs(length(e, h, k) - 1) < 1e-4
			and math.abs(length(f, i, l) - 1) < 1e-4
			and math.abs(f32(d * e + g * h + j * k)) < 1e-4
			and length(f32(cx - f), f32(cy - i), f32(cz - l)) < 1e-4,
		"unsupported: query requires an orthonormal CFrame"
	)
	return solid
end
local function box(cf: Frame, sz: Vec): Shape
	vec(sz)
	local x, y, z = sz.X, sz.Y, sz.Z
	assert(x > 0 and y > 0 and z > 0, "query size must be positive")
	return { frame = cf, half = { X = f32(x / 2), Y = f32(y / 2), Z = f32(z / 2) }, solid = solidOf(cf) }
end
local function ball(pos: Vec, r: number): Shape
	vec(pos)
	assert(r * 0 == 0, "query values must be finite")
	assert(r >= 0, "query radius must be nonnegative")
	local frame, half = D.CFrame.new(pos), f32(r)
	return { frame = frame, half = { X = half, Y = half, Z = half }, solid = Solid.create(frame), radius = r }
end
local function owningWorld(p: Inst): Inst?
	local par = p.Parent
	while par do
		if par:IsA "WorldRoot" then
			return par
		end
		par = par.Parent
	end
	return nil
end

local function attach(env: Environment.Environment, selectOverride: ((Index.Select) -> Index.Select)?)
	local terrain, worlds, P = Terrain.attach(env), attachRules(env), env.propertyOf
	local function worldOf(o: Inst): Inst
		return if o:IsA "PhysicsService" or o:IsA "Workspace" then env.root else o
	end
	local function rules(o: Inst): Rules
		local w = worldOf(o)
		local r = worlds[w] or { groups = { Default = true }, masks = {} }
		worlds[w] = r
		return r
	end
	local function collidable(o: Inst, a: string, b: string): boolean
		local r = rules(o)
		return not (r.groups[a] and r.groups[b] and r.masks[a] and r.masks[a][b] == false)
	end
	local function register(o: Inst, n: string)
		assert(type(n) == "string" and #n > 0, "collision group name must be nonempty")
		rules(o).groups[n] = true
		env.hiddenChanged(worldOf(o), "collision groups")
	end
	local function isReg(o: Inst, n: string): boolean
		return rules(o).groups[n] == true
	end
	local function setColl(o: Inst, a: string, b: string, on: boolean)
		local r = rules(o)
		assert(r.groups[a] and r.groups[b], "collision groups must be registered")
		assert(type(on) == "boolean", "collision status must be boolean")
		r.masks[a], r.masks[b] = r.masks[a] or {}, r.masks[b] or {}
		r.masks[a][b], r.masks[b][a] = on, on
		env.hiddenChanged(worldOf(o), "collision groups")
	end
	local function unreg(o: Inst, n: string)
		local r = rules(o)
		assert(n ~= "Default", "cannot unregister Default")
		r.groups[n], r.masks[n] = nil, nil
		for _, m in r.masks do
			m[n] = nil
		end
		env.hiddenChanged(worldOf(o), "collision groups")
	end
	for _, c in COLL_CLASSES do
		env.fake(c .. ".RegisterCollisionGroup", register)
		env.fake(c .. ".IsCollisionGroupRegistered", isReg)
		env.fake(c .. ".CollisionGroupSetCollidable", setColl)
		env.fake(c .. ".CollisionGroupsAreCollidable", collidable)
		env.fake(c .. ".UnregisterCollisionGroup", unreg)
	end
	local function listed(p: Inst, flt: { unknown }): boolean
		for _, cand in flt do
			assert(Names.kind(cand) == "Instance", "query filters require Instances")
			local obj = env.assertInstance(cand)
			if p == obj or p:IsDescendantOf(obj) then
				return true
			end
		end
		return false
	end
	local function shape(p: Inst, bnd: boolean): Shape
		assert(env.isAlive(p) and (p:IsA "BasePart" or p:IsA "Terrain"), "query requires a live BasePart")
		local cf, sz = P(p, "CFrame"), P(p, "Size")
		if p:IsA "Terrain" then
			assert(cf ~= nil and sz ~= nil, "unsupported_content: Terrain requires authored CFrame and Size bounds")
		end
		local res = box(Frames.expect(cf, 1), Vectors.expect3(sz, 1))
		if not bnd and p.ClassName == "Part" then
			local k = Enums.itemValue(P(p, "Shape")).Name
			assert(k == "Block" or k == "Ball" or k == "Cylinder", "unsupported_content: Part shape " .. k)
			if k == "Ball" then
				assert(
					res.half.X == res.half.Y and res.half.Y == res.half.Z,
					"unsupported_content: nonuniform Ball collision geometry"
				)
				res.radius = res.half.X
			end
		elseif not bnd then
			assert(
				p:IsA "MeshPart"
					or p:IsA "Terrain"
					or p:IsA "PartOperation"
					or p:IsA "Seat"
					or p:IsA "SpawnLocation"
					or p.ClassName == "TrussPart",
				"unsupported_content: collision geometry for " .. p.ClassName
			)
		end
		return res
	end
	local select = Index.attach(env, function(p: Inst): Shape
		return shape(p, false)
	end, owningWorld)
	select = if selectOverride then selectOverride(select) else select
	local function matches(w: Inst, pr: Filter, skip: Inst?, p: Inst): boolean
		if p == skip or not (p:IsA "BasePart" or p:IsA "Terrain") or owningWorld(p) ~= w then
			return false
		end
		local leg, ft = listed(p, pr.FilterDescendantsInstances), pr.FilterType.Name
		if (ft == "Include" and not leg) or (ft == "Exclude" and leg) then
			return false
		end
		if
			(pr.IncludeInstances and not listed(p, pr.IncludeInstances))
			or (pr.ExcludeInstances and listed(p, pr.ExcludeInstances))
		then
			return false
		end
		if pr.BruteForceAllSlow then
			return true
		end
		local isT = p:IsA "Terrain"
		local cc = isT or P(p, "CanCollide") == true
		if if pr.RespectCanCollide then not cc else not cc and P(p, "CanQuery") ~= true then
			return false
		end
		local grp = if isT then "Default" else P(p, "CollisionGroup")
		assert(type(grp) == "string", "query collision group must be a string")
		return collidable(w, pr.CollisionGroup, grp)
	end
	local function cast(w: Inst, src: Shape, dir: Vec, sup: D.RaycastParamsValue?, skip: Inst?, isRay: boolean): Result?
		vec(dir)
		local pr, len = sup or DEF_RAY, dir.Magnitude
		assert(D.typeName(pr) == "RaycastParams", "cast requires RaycastParams")
		assert(pr.Margin == 0 and pr.SizeGradient == 0, "unsupported: cast Margin and SizeGradient must be zero")
		assert(len <= (if isRay then 15000 else 1024), "cast direction exceeds maximum distance")
		assert(
			isRay or (src.half.X <= 256 and src.half.Y <= 256 and src.half.Z <= 256),
			"cast shape exceeds maximum size 512"
		)
		local bp: Inst?, bd, bpos: Vec?, bnorm: Vec?, bmat: unknown = nil, math.huge, nil, nil, nil
		for _, p in select(w, src, dir) do
			if not matches(w, pr, skip, p) then
				continue
			end
			local t: number?, n: Vec?, pos: Vec?, mat: unknown
			if p:IsA "Terrain" and terrain.authored(p) then
				assert(isRay, "unsupported_content: authored terrain supports rays only")
				local hit = if len > 0 then terrain.ray(p, src.frame.Position, dir, pr.IgnoreWater) else nil
				if hit then
					t, n, pos, mat = hit.t, hit.normal, src.frame.Position + dir * hit.t, hit.material
				end
			else
				mat = P(p, "Material")
				if p:IsA "Terrain" then
					assert(mat ~= nil, "unsupported_content: Terrain requires a uniform authored Material")
					if pr.IgnoreWater and Enums.itemValue(mat).Name == "Water" then
						continue
					end
				end
				local tgt = shape(p, false)
				if len == 0 then
					continue
				end
				t, n, pos = (if isRay then Geometry.ray else Geometry.cast)(src, dir, tgt)
			end
			if t ~= nil and t * len < bd then
				bp, bd, bpos, bnorm, bmat = p, t * len, pos, n, mat
			end
		end
		if bp == nil then
			return nil
		end
		local res = Names.make(
			resultKind,
			{ Instance = bp, Position = assert(bpos), Normal = assert(bnorm), Distance = bd, Material = bmat }
		)
		results[res] = res
		return res
	end
	local function overlap(w: Inst, src: Shape, sup: D.OverlapParamsValue?, skip: Inst?, bnd: boolean): { Inst }
		local pr = sup or DEF_OVL
		assert(D.typeName(pr) == "OverlapParams", "overlap requires OverlapParams")
		assert(pr.MaxParts >= 0, "MaxParts must be nonnegative")
		assert(pr.Tolerance == 0, "unsupported: nonzero overlap Tolerance")
		local out: { Inst } = {}
		for _, p in select(w, src, V.zero) do
			if matches(w, pr, skip, p) and not p:IsA "Terrain" and Geometry.overlaps(src, shape(p, bnd)) then
				out[#out + 1] = p
			end
		end
		while pr.MaxParts > 0 and #out > pr.MaxParts do
			table.remove(out)
		end
		return out
	end
	env.fake("WorldRoot.Raycast", function(w: Inst, o: Vec, d: Vec, p: D.RaycastParamsValue?): Result?
		return cast(w, ball(o, 0), d, p, nil, true)
	end)
	env.fake("WorldRoot.Blockcast", function(w: Inst, cf: Frame, sz: Vec, d: Vec, p: D.RaycastParamsValue?): Result?
		return cast(w, box(cf, sz), d, p, nil, false)
	end)
	env.fake("WorldRoot.Spherecast", function(w: Inst, o: Vec, r: number, d: Vec, p: D.RaycastParamsValue?): Result?
		assert(r > 0, "Spherecast radius must be positive")
		return cast(w, ball(o, r), d, p, nil, false)
	end)
	env.fake(
		"WorldRoot.Shapecast",
		function(w: Inst, pt: Inst, d: Vec, p: D.RaycastParamsValue?, fo: Frame?, so: Vec?): Result?
			assert(fo == nil and so == nil, "unsupported: Shapecast overrides")
			assert(not pt:IsA "Terrain", "unsupported_content: Shapecast cannot cast Terrain")
			return cast(w, shape(pt, false), d, p, pt, false)
		end
	)
	env.fake("WorldRoot.GetPartBoundsInBox", function(w: Inst, cf: Frame, sz: Vec, p: D.OverlapParamsValue?): { Inst }
		return overlap(w, box(cf, sz), p, nil, true)
	end)
	env.fake("WorldRoot.GetPartBoundsInRadius", function(w: Inst, o: Vec, r: number, p: D.OverlapParamsValue?): { Inst }
		return overlap(w, ball(o, r), p, nil, true)
	end)
	env.fake("WorldRoot.GetPartsInPart", function(w: Inst, pt: Inst, p: D.OverlapParamsValue?): { Inst }
		assert(owningWorld(pt) == w, "GetPartsInPart source must be in the same WorldRoot")
		return overlap(w, shape(pt, false), p, pt, false)
	end)
end

local function expectResult(v: unknown): Result
	return assert(results[v], "expected a simulated RaycastResult")
end

return { attach = attach, expectResult = expectResult }
