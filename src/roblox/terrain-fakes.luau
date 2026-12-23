--!strict
local Environment = require "./environment-types"
local D = require "./datatypes"
local Hidden = require "./hidden-state"

type Inst = Environment.Instance
type Vec = D.Vector3Value
type Frame = D.CFrameValue
type Volume = { frame: Frame, half: Vec, kind: string }
type Edit = { volume: Volume, material: D.EnumMember, source: D.EnumMember? }
type Span = { first: number, last: number, entry: Vec, exit: Vec, edit: Edit }
type Boundary = { t: number, normal: Vec }
export type Hit = { t: number, normal: Vec, material: D.EnumMember }
export type Controller = { authored: (Inst) -> boolean, ray: (Inst, Vec, Vec, boolean) -> Hit? }

local V = D.Vector3
local attachEdits = Hidden.registry<<{ Edit }>>("terrain", function(rows: { Edit }): { Edit }
	return table.clone(rows)
end)
local function byT(a: Boundary, b: Boundary): boolean
	return a.t < b.t
end
local function finite(n: number)
	assert(n * 0 == 0, "terrain values must be finite")
end
local function vec(v: Vec)
	assert(D.typeName(v) == "Vector3", "terrain requires Vector3")
	assert((v.X * 0 + v.Y * 0 + v.Z * 0) == 0, "terrain values must be finite")
end
local function vol(cf: Frame, sz: Vec, kind: string): Volume
	assert(D.typeName(cf) == "CFrame", "terrain requires CFrame")
	local a, b, c, d, e, f, g, h, i, j, k, l = cf:GetComponents()
	assert(
		(a * 0 + b * 0 + c * 0 + d * 0 + e * 0 + f * 0 + g * 0 + h * 0 + i * 0 + j * 0 + k * 0 + l * 0) == 0,
		"terrain values must be finite"
	)
	vec(sz)
	assert(sz.X > 0 and sz.Y > 0 and sz.Z > 0, "terrain dimensions must be positive")
	local x, y, z = cf.RightVector, cf.UpVector, cf.ZVector
	assert(
		math.abs(x.Magnitude - 1) < 1e-4
			and math.abs(y.Magnitude - 1) < 1e-4
			and math.abs(z.Magnitude - 1) < 1e-4
			and math.abs(x:Dot(y)) < 1e-4
			and (x:Cross(y) - z).Magnitude < 1e-4,
		"terrain requires an orthonormal CFrame"
	)
	return { frame = cf, half = sz / 2, kind = kind }
end
local function mat(v: D.EnumMember)
	assert(D.typeName(v) == "EnumItem" and D.enumType(v) == "Material", "terrain requires Enum.Material")
end
local function regionBox(reg: D.Region3Value, res: number): Volume
	assert(D.typeName(reg) == "Region3", "terrain requires Region3")
	assert(res == 4, "terrain voxel resolution must be four")
	local box = vol(reg.CFrame, reg.Size, "box")
	local c0, c1 = reg.CFrame.Position - box.half, reg.CFrame.Position + box.half
	assert(
		c0.X % 4 == 0 and c0.Y % 4 == 0 and c0.Z % 4 == 0 and c1.X % 4 == 0 and c1.Y % 4 == 0 and c1.Z % 4 == 0,
		"terrain region must align to four"
	)
	assert(reg.Size.X * reg.Size.Y * reg.Size.Z / 64 <= 4194304, "terrain region exceeds voxel limit")
	return box
end
local function interval(edit: Edit, orig: Vec, dir: Vec): Span?
	local s = edit.volume
	local p, d = s.frame:PointToObjectSpace(orig), s.frame:VectorToObjectSpace(dir)
	local near, far, entry, exit = -math.huge, math.huge, V.zero, V.zero
	local function clip(t0: number, t1: number, a: Vec, b: Vec)
		if t0 > t1 then
			t0, t1, a, b = t1, t0, b, a
		end
		if t0 > near then
			near, entry = t0, a
		end
		if t1 < far then
			far, exit = t1, b
		end
	end
	local function slab(o: number, dl: number, h: number, ax: Vec): boolean
		if dl == 0 then
			return if edit.source ~= nil then o >= -h and o < h else math.abs(o) <= h
		end
		clip((-h - o) / dl, (h - o) / dl, -ax, ax)
		return near <= far
	end
	if s.kind == "box" then
		if
			not (
				slab(p.X, d.X, s.half.X, V.xAxis)
				and slab(p.Y, d.Y, s.half.Y, V.yAxis)
				and slab(p.Z, d.Z, s.half.Z, V.zAxis)
			)
		then
			return nil
		end
	else
		local sph = s.kind == "ball"
		local a = d.X * d.X + d.Z * d.Z + (if sph then d.Y * d.Y else 0)
		local b = p.X * d.X + p.Z * d.Z + (if sph then p.Y * d.Y else 0)
		local c = p.X * p.X + p.Z * p.Z + (if sph then p.Y * p.Y else 0) - s.half.X ^ 2
		if a == 0 then
			if c > 0 then
				return nil
			end
		else
			local disc = b * b - a * c
			if disc < 0 then
				return nil
			end
			local sq = math.sqrt(disc)
			local t0, t1 = (-b - sq) / a, (-b + sq) / a
			local q0, q1 = p + d * t0, p + d * t1
			clip(
				t0,
				t1,
				(if sph then q0 else V.new(q0.X, 0, q0.Z)).Unit,
				(if sph then q1 else V.new(q1.X, 0, q1.Z)).Unit
			)
		end
		if not sph and not slab(p.Y, d.Y, s.half.Y, V.yAxis) then
			return nil
		end
	end
	if near > far or far < 0 or near > 1 then
		return nil
	end
	return {
		first = near,
		last = far,
		entry = s.frame:VectorToWorldSpace(entry),
		exit = s.frame:VectorToWorldSpace(exit),
		edit = edit,
	}
end

local function attach(env: Environment.Environment): Controller
	local edits, air, water = attachEdits(env), D.Enum.Material.Air, D.Enum.Material.Water
	local function append(t: Inst, edit: Edit)
		local rows = edits[t] or {}
		edits[t], rows[#rows + 1] = rows, edit
		env.hiddenChanged(t, "terrain")
	end
	local function fill(t: Inst, s: Volume, v: D.EnumMember)
		mat(v)
		append(t, { volume = s, material = v })
	end
	env.fake("Terrain.FillBlock", function(t: Inst, cf: Frame, sz: Vec, v: D.EnumMember)
		fill(t, vol(cf, sz, "box"), v)
	end)
	env.fake("Terrain.FillBall", function(t: Inst, ctr: Vec, r: number, v: D.EnumMember)
		vec(ctr)
		finite(r)
		fill(t, vol(D.CFrame.new(ctr), V.one * (r * 2), "ball"), v)
	end)
	env.fake("Terrain.FillCylinder", function(t: Inst, cf: Frame, h: number, r: number, v: D.EnumMember)
		finite(h)
		finite(r)
		fill(t, vol(cf, V.new(r * 2, h, r * 2), "cylinder"), v)
	end)
	env.fake("Terrain.Clear", function(t: Inst)
		edits[t] = {}
		env.hiddenChanged(t, "terrain")
	end)
	env.fake(
		"Terrain.ReplaceMaterial",
		function(t: Inst, reg: D.Region3Value, res: number, src: D.EnumMember, dst: D.EnumMember)
			local box = regionBox(reg, res)
			mat(src)
			mat(dst)
			append(t, { volume = box, material = dst, source = src })
		end
	)
	env.fake(
		"Terrain.WriteVoxels",
		function(t: Inst, reg: D.Region3Value, res: number, mats: { { { D.EnumMember } } }, occ: { { { number } } })
			local box = regionBox(reg, res)
			local sz, min = reg.Size / 4, reg.CFrame.Position - box.half
			assert(#mats == sz.X and #occ == sz.X, "voxel width mismatch")
			local pending: { Edit } = { { volume = box, material = air } }
			for x = 1, sz.X do
				assert(#mats[x] == sz.Y and #occ[x] == sz.Y, "voxel height mismatch")
				for y = 1, sz.Y do
					assert(#mats[x][y] == sz.Z and #occ[x][y] == sz.Z, "voxel depth mismatch")
					for z = 1, sz.Z do
						local val, amt = mats[x][y][z], occ[x][y][z]
						mat(val)
						finite(amt)
						assert(amt >= 0 and amt <= 1, "voxel occupancy must be between zero and one")
						if amt > 0 and val ~= air then
							local dim = V.new(4, 4 * amt, 4)
							local ctr = min + V.new((x - 1) * 4, (y - 1) * 4, (z - 1) * 4) + dim / 2
							pending[#pending + 1] = { volume = vol(D.CFrame.new(ctr), dim, "box"), material = val }
						end
					end
				end
			end
			for _, edit in pending do
				append(t, edit)
			end
		end
	)
	return {
		authored = function(t)
			return edits[t] ~= nil
		end,
		ray = function(t: Inst, orig: Vec, dir: Vec, ignoreWater: boolean): Hit?
			local list = edits[t]
			if not list then
				return nil
			end
			local spans: { Span }, bounds: { Boundary } = {}, {}
			for _, edit in list do
				local span = interval(edit, orig, dir)
				if span then
					spans[#spans + 1] = span
					bounds[#bounds + 1] = { t = span.first, normal = span.entry }
					bounds[#bounds + 1] = { t = span.last, normal = -span.exit }
				end
			end
			table.sort(bounds, byT)
			local function at(u: number): D.EnumMember
				local cur = air
				for _, sp in spans do
					if
						u >= sp.first
						and u < sp.last
						and (sp.edit.source == nil or (cur ~= air and cur == sp.edit.source))
					then
						cur = sp.edit.material
					end
				end
				return if ignoreWater and cur == water then air else cur
			end
			for i, b in bounds do
				local u, prev = b.t, if i > 1 then bounds[i - 1].t else b.t - 1
				if u < 0 or u > 1 or prev == u then
					continue
				end
				local nxt = i + 1
				while nxt <= #bounds and bounds[nxt].t == u do
					nxt += 1
				end
				local flw = if nxt <= #bounds then bounds[nxt].t else u + 1
				local before, after = at((prev + u) / 2), at((u + flw) / 2)
				if after ~= air and (before == air or before == water and after ~= water) then
					return { t = u, normal = b.normal, material = after }
				end
			end
			return nil
		end,
	}
end

return { attach = attach }
