--!strict
local D = require "./datatypes"
local Float = require "./datatypes/float"
local Solid = require "./query-solid"
type Vec = D.Vector3Value
type Frame = D.CFrameValue
export type Shape = { frame: Frame, half: Solid.Half, solid: Solid.Solid, radius: number? }
local V = D.Vector3
local f32 = Float.f32

local function basis(solid: Solid.Solid, out: { number }, at: number)
	for axis = 1, 3 do
		out[at + 1], out[at + 2], out[at + 3] = solid[3 + axis], solid[6 + axis], solid[9 + axis]
		at += 3
	end
end
local function separating(a: Shape, b: Shape): ({ number }, number)
	local out = table.create(45, 0)
	basis(a.solid, out, 0)
	basis(b.solid, out, 9)
	local count = 18
	for i = 0, 6, 3 do
		local x1, y1, z1 = out[i + 1], out[i + 2], out[i + 3]
		for j = 9, 15, 3 do
			local x2, y2, z2 = out[j + 1], out[j + 2], out[j + 3]
			local cx, cy, cz = f32(y1 * z2 - z1 * y2), f32(z1 * x2 - x1 * z2), f32(x1 * y2 - y1 * x2)
			local length = math.sqrt(cx * cx + cy * cy + cz * cz)
			if f32(length) > 1e-7 then
				local inverse = f32(1 / f32(length))
				out[count + 1], out[count + 2], out[count + 3] = f32(cx * inverse), f32(cy * inverse), f32(cz * inverse)
				count += 3
			end
		end
	end
	return out, count
end
local function proj(axes: { number }, at: number, h: Solid.Half, x: number, y: number, z: number): number
	return h.X * math.abs(f32(axes[at + 1] * x + axes[at + 2] * y + axes[at + 3] * z))
		+ h.Y * math.abs(f32(axes[at + 4] * x + axes[at + 5] * y + axes[at + 6] * z))
		+ h.Z * math.abs(f32(axes[at + 7] * x + axes[at + 8] * y + axes[at + 9] * z))
end
local function offset(a: Shape, b: Shape): (number, number, number)
	local p, q = a.solid, b.solid
	return f32(p[1] - q[1]), f32(p[2] - q[2]), f32(p[3] - q[3])
end
local function overlaps(a: Shape, b: Shape): boolean
	local at = a.solid
	if a.radius and b.radius then
		return Solid.distance(at[1], at[2], at[3], b.solid[1], b.solid[2], b.solid[3]) <= a.radius + b.radius
	elseif a.radius then
		local x, y, z = at[1], at[2], at[3]
		return Solid.distance(x, y, z, Solid.closest(b.solid, b.half, x, y, z)) <= a.radius
	elseif b.radius then
		return overlaps(b, a)
	end
	local dx, dy, dz = offset(a, b)
	local axes, count = separating(a, b)
	for i = 0, count - 3, 3 do
		local x, y, z = axes[i + 1], axes[i + 2], axes[i + 3]
		if
			math.abs(f32(dx * x + dy * y + dz * z))
			> proj(axes, 0, a.half, x, y, z) + proj(axes, 9, b.half, x, y, z)
		then
			return false
		end
	end
	return true
end
local function sphereBox(sph: Shape, box: Shape, dir: Vec): (number?, Vec?, Vec?)
	local center, h = sph.solid, box.half
	local ox, oy, oz = Solid.toLocal(box.solid, center[1], center[2], center[3])
	local dx, dy, dz = Solid.turnToLocal(box.solid, dir.X, dir.Y, dir.Z)
	local hx, hy, hz = h.X, h.Y, h.Z
	local times = { 0, 1 }
	local function add(ov: number, dv: number, hv: number)
		if dv ~= 0 then
			for s = -1, 1, 2 do
				local t = (s * hv - ov) / dv
				if t > 0 and t < 1 then
					times[#times + 1] = t
				end
			end
		end
	end
	add(ox, dx, hx)
	add(oy, dy, hy)
	add(oz, dz, hz)
	table.sort(times)
	local r2 = assert(sph.radius) ^ 2
	for i = 1, #times - 1 do
		local t0, t1 = times[i], times[i + 1]
		local mid, aa, bb, cc = (t0 + t1) / 2, 0, 0, -r2
		local function acc(ov: number, dv: number, hv: number)
			local pos = ov + dv * mid
			if math.abs(pos) > hv then
				local off = ov - (if pos > 0 then hv else -hv)
				aa, bb, cc = aa + dv * dv, bb + off * dv, cc + off * off
			end
		end
		acc(ox, dx, hx)
		acc(oy, dy, hy)
		acc(oz, dz, hz)
		local disc = bb * bb - aa * cc
		if aa > 0 and disc >= 0 then
			local t = (-bb - math.sqrt(disc)) / aa
			if t >= t0 - 1e-7 and t <= t1 + 1e-7 and t >= 0 and t <= 1 then
				local ctr = sph.frame.Position + dir * t
				local pt = V.new(Solid.closest(box.solid, h, ctr.X, ctr.Y, ctr.Z))
				local off = ctr - pt
				if off.Magnitude > 0 then
					return t, off.Unit, pt
				end
			end
		end
	end
	return nil, nil, nil
end
local function contactSide(src: Shape, dst: Shape, pts: { number })
	local corners: { number }, h, target, dh = {}, src.half, dst.solid, dst.half
	for x = -1, 1, 2 do
		for y = -1, 1, 2 do
			for z = -1, 1, 2 do
				local cx, cy, cz = Solid.toWorld(src.solid, x * h.X, y * h.Y, z * h.Z)
				local at = #corners
				corners[at + 1], corners[at + 2], corners[at + 3] = cx, cy, cz
			end
		end
	end
	for i = 0, 7 do
		local px, py, pz = corners[i * 3 + 1], corners[i * 3 + 2], corners[i * 3 + 3]
		if Solid.distance(px, py, pz, Solid.closest(target, dh, px, py, pz)) < 1e-4 then
			local at = #pts
			pts[at + 1], pts[at + 2], pts[at + 3] = px, py, pz
		end
		local ox, oy, oz = Solid.toLocal(target, px, py, pz)
		for j = i + 1, 7 do
			local df = bit32.bxor(i, j)
			if df ~= 1 and df ~= 2 and df ~= 4 then
				continue
			end
			local ex, ey, ez = f32(corners[j * 3 + 1] - px), f32(corners[j * 3 + 2] - py), f32(corners[j * 3 + 3] - pz)
			local dx, dy, dz = Solid.turnToLocal(target, ex, ey, ez)
			local near, far = 0, 1
			local function clip(ov: number, dv: number, hv: number)
				if math.abs(dv) < 1e-8 then
					if math.abs(ov) > hv + 1e-4 then
						near, far = 1, 0
					end
				else
					local a, b = (-hv - ov) / dv, (hv - ov) / dv
					near, far = math.max(near, math.min(a, b)), math.min(far, math.max(a, b))
				end
			end
			clip(ox, dx, dh.X)
			clip(oy, dy, dh.Y)
			clip(oz, dz, dh.Z)
			if near <= far + 1e-7 then
				local t, at = f32(near), #pts
				pts[at + 1], pts[at + 2], pts[at + 3] =
					f32(px + f32(ex * t)), f32(py + f32(ey * t)), f32(pz + f32(ez * t))
			end
		end
	end
end
local function cast(a: Shape, dir: Vec, b: Shape): (number?, Vec?, Vec?)
	if overlaps(a, b) then
		return nil, nil, nil
	elseif a.radius and b.radius then
		local o = a.frame.Position - b.frame.Position
		local aa, bb, cc = dir:Dot(dir), o:Dot(dir), o:Dot(o) - (a.radius + b.radius) ^ 2
		local disc = bb * bb - aa * cc
		local t = if aa ~= 0 and disc >= 0 then (-bb - math.sqrt(disc)) / aa else -1
		if t >= 0 and t <= 1 then
			local n = (o + dir * t).Unit
			return t, n, b.frame.Position + n * b.radius
		end
		return nil, nil, nil
	elseif a.radius then
		return sphereBox(a, b, dir)
	elseif b.radius then
		local t, n = sphereBox(b, a, -dir)
		if t ~= nil then
			local rn = -assert(n)
			return t, rn, b.frame.Position + rn * b.radius
		end
		return nil, nil, nil
	end
	local dx, dy, dz = offset(a, b)
	local vx, vy, vz = dir.X, dir.Y, dir.Z
	local near, far, normal, sign = -math.huge, math.huge, -1, 1
	local axes, count = separating(a, b)
	for i = 0, count - 3, 3 do
		local x, y, z = axes[i + 1], axes[i + 2], axes[i + 3]
		local r = proj(axes, 0, a.half, x, y, z) + proj(axes, 9, b.half, x, y, z)
		local off, spd = f32(dx * x + dy * y + dz * z), f32(vx * x + vy * y + vz * z)
		if math.abs(spd) < 1e-9 then
			if math.abs(off) > r then
				return nil, nil, nil
			end
		else
			local t0, t1, face = (-r - off) / spd, (r - off) / spd, -1
			if t0 > t1 then
				t0, t1, face = t1, t0, 1
			end
			if t0 > near then
				near, normal, sign = t0, i, face
			end
			far = math.min(far, t1)
			if near > far then
				return nil, nil, nil
			end
		end
	end
	if near < 0 or near > 1 then
		return nil, nil, nil
	end
	local norm = if normal < 0
		then V.zero
		else V.new(sign * axes[normal + 1], sign * axes[normal + 2], sign * axes[normal + 3])
	local frame, pts: { number } = a.frame + dir * near, {}
	local moved: Shape = { frame = frame, half = a.half, solid = Solid.create(frame) }
	contactSide(moved, b, pts)
	contactSide(b, moved, pts)
	assert(#pts > 0, "unsupported: unable to resolve box contact at this numeric precision")
	local x, y, z = 0, 0, 0
	for at = 1, #pts, 3 do
		x = f32(x + pts[at])
		y = f32(y + pts[at + 1])
		z = f32(z + pts[at + 2])
	end
	local total = #pts // 3
	return near, norm, V.new(x / total, y / total, z / total)
end
local function ray(a: Shape, dir: Vec, b: Shape): (number?, Vec?, Vec?)
	if b.radius then
		return cast(a, dir, b)
	end
	local origin, h = a.solid, b.half
	local ox, oy, oz = Solid.toLocal(b.solid, origin[1], origin[2], origin[3])
	local dx, dy, dz = Solid.turnToLocal(b.solid, dir.X, dir.Y, dir.Z)
	local near, far, nx, ny, nz = -math.huge, math.huge, 0, 0, 0
	local function slab(ov: number, dv: number, hv: number, ax: number, ay: number, az: number): boolean
		if dv == 0 then
			return math.abs(ov) <= hv
		end
		local t0, t1, sign = (-hv - ov) / dv, (hv - ov) / dv, -1
		if t0 > t1 then
			t0, t1, sign = t1, t0, 1
		end
		if t0 > near then
			near, nx, ny, nz = t0, sign * ax, sign * ay, sign * az
		end
		far = math.min(far, t1)
		return near <= far
	end
	if
		not (slab(ox, dx, h.X, 1, 0, 0) and slab(oy, dy, h.Y, 0, 1, 0) and slab(oz, dz, h.Z, 0, 0, 1))
		or near < 0
		or near > 1
	then
		return nil, nil, nil
	end
	return near, V.new(Solid.turnToWorld(b.solid, nx, ny, nz)), a.frame.Position + dir * near
end

return { overlaps = overlaps, cast = cast, ray = ray }
