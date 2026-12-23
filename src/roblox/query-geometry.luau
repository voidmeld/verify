--!strict
local D = require "./datatypes"
local Float = require "./datatypes/float"
type Vec = D.Vector3Value
type Frame = D.CFrameValue
export type Shape = { frame: Frame, half: Vec, radius: number? }
local V = D.Vector3
local f32 = Float.f32

local function closest(s: Shape, pt: Vec): Vec
	local p, h = s.frame:PointToObjectSpace(pt), s.half
	return s.frame * V.new(math.clamp(p.X, -h.X, h.X), math.clamp(p.Y, -h.Y, h.Y), math.clamp(p.Z, -h.Z, h.Z))
end
local function basis(frame: Frame, out: { number }, at: number)
	local _, _, _, r1, r2, r3, r4, r5, r6, r7, r8, r9 = frame:GetComponents()
	out[at + 1], out[at + 2], out[at + 3] = r1, r4, r7
	out[at + 4], out[at + 5], out[at + 6] = r2, r5, r8
	out[at + 7], out[at + 8], out[at + 9] = r3, r6, r9
end
local function separating(a: Shape, b: Shape): ({ number }, number)
	local out = table.create(45, 0)
	basis(a.frame, out, 0)
	basis(b.frame, out, 9)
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
local function proj(axes: { number }, at: number, h: Vec, x: number, y: number, z: number): number
	return h.X * math.abs(f32(axes[at + 1] * x + axes[at + 2] * y + axes[at + 3] * z))
		+ h.Y * math.abs(f32(axes[at + 4] * x + axes[at + 5] * y + axes[at + 6] * z))
		+ h.Z * math.abs(f32(axes[at + 7] * x + axes[at + 8] * y + axes[at + 9] * z))
end
local function offset(a: Shape, b: Shape): (number, number, number)
	local ax, ay, az = a.frame:GetComponents()
	local bx, by, bz = b.frame:GetComponents()
	return f32(ax - bx), f32(ay - by), f32(az - bz)
end
local function overlaps(a: Shape, b: Shape): boolean
	if a.radius and b.radius then
		return (a.frame.Position - b.frame.Position).Magnitude <= a.radius + b.radius
	elseif a.radius then
		return (a.frame.Position - closest(b, a.frame.Position)).Magnitude <= a.radius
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
	local o, d, h = box.frame:PointToObjectSpace(sph.frame.Position), box.frame:VectorToObjectSpace(dir), box.half
	local ox, oy, oz, dx, dy, dz, hx, hy, hz = o.X, o.Y, o.Z, d.X, d.Y, d.Z, h.X, h.Y, h.Z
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
				local pt = closest(box, ctr)
				local off = ctr - pt
				if off.Magnitude > 0 then
					return t, off.Unit, pt
				end
			end
		end
	end
	return nil, nil, nil
end
local function contactSide(src: Shape, dst: Shape, pts: { Vec })
	local corners: { Vec }, h, dh = {}, src.half, dst.half
	for x = -1, 1, 2 do
		for y = -1, 1, 2 do
			for z = -1, 1, 2 do
				corners[#corners + 1] = src.frame * V.new(x * h.X, y * h.Y, z * h.Z)
			end
		end
	end
	for i, p in corners do
		if (p - closest(dst, p)).Magnitude < 1e-4 then
			pts[#pts + 1] = p
		end
		for j = i + 1, #corners do
			local df = bit32.bxor(i - 1, j - 1)
			if df ~= 1 and df ~= 2 and df ~= 4 then
				continue
			end
			local q = corners[j]
			local o, d, near, far = dst.frame:PointToObjectSpace(p), dst.frame:VectorToObjectSpace(q - p), 0, 1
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
			clip(o.X, d.X, dh.X)
			clip(o.Y, d.Y, dh.Y)
			clip(o.Z, d.Z, dh.Z)
			if near <= far + 1e-7 then
				pts[#pts + 1] = p + (q - p) * near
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
	local moved: Shape, pts: { Vec } = { frame = a.frame + dir * near, half = a.half }, {}
	contactSide(moved, b, pts)
	contactSide(b, moved, pts)
	assert(#pts > 0, "unsupported: unable to resolve box contact at this numeric precision")
	local sum = V.zero
	for _, p in pts do
		sum += p
	end
	return near, norm, sum / #pts
end
local function ray(a: Shape, dir: Vec, b: Shape): (number?, Vec?, Vec?)
	if b.radius then
		return cast(a, dir, b)
	end
	local o, d, h, near, far, norm =
		b.frame:PointToObjectSpace(a.frame.Position),
		b.frame:VectorToObjectSpace(dir),
		b.half,
		-math.huge,
		math.huge,
		V.zero
	local function slab(ov: number, dv: number, hv: number, ax: Vec): boolean
		if dv == 0 then
			return math.abs(ov) <= hv
		end
		local t0, t1, face = (-hv - ov) / dv, (hv - ov) / dv, -ax
		if t0 > t1 then
			t0, t1, face = t1, t0, ax
		end
		if t0 > near then
			near, norm = t0, face
		end
		far = math.min(far, t1)
		return near <= far
	end
	if
		not (slab(o.X, d.X, h.X, V.xAxis) and slab(o.Y, d.Y, h.Y, V.yAxis) and slab(o.Z, d.Z, h.Z, V.zAxis))
		or near < 0
		or near > 1
	then
		return nil, nil, nil
	end
	return near, b.frame:VectorToWorldSpace(norm), a.frame.Position + dir * near
end

return { overlaps = overlaps, cast = cast, ray = ray }
