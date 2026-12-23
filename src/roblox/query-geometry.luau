--!strict
local D = require "./datatypes"
type Vec = D.Vector3Value
type Frame = D.CFrameValue
export type Shape = { frame: Frame, half: Vec, radius: number? }
local V = D.Vector3

local function closest(s: Shape, pt: Vec): Vec
	local p, h = s.frame:PointToObjectSpace(pt), s.half
	return s.frame * V.new(math.clamp(p.X, -h.X, h.X), math.clamp(p.Y, -h.Y, h.Y), math.clamp(p.Z, -h.Z, h.Z))
end
local function separating(a: Shape, b: Shape): { Vec }
	local af, bf = a.frame, b.frame
	local aa, bb = { af.RightVector, af.UpVector, af.ZVector }, { bf.RightVector, bf.UpVector, bf.ZVector }
	local out = { aa[1], aa[2], aa[3], bb[1], bb[2], bb[3] }
	for _, x in aa do
		for _, y in bb do
			local c = x:Cross(y)
			if c.Magnitude > 1e-7 then
				out[#out + 1] = c.Unit
			end
		end
	end
	return out
end
local function proj(s: Shape, ax: Vec): number
	local f, h = s.frame, s.half
	return h.X * math.abs(f.RightVector:Dot(ax))
		+ h.Y * math.abs(f.UpVector:Dot(ax))
		+ h.Z * math.abs(f.ZVector:Dot(ax))
end
local function overlaps(a: Shape, b: Shape): boolean
	if a.radius and b.radius then
		return (a.frame.Position - b.frame.Position).Magnitude <= a.radius + b.radius
	elseif a.radius then
		return (a.frame.Position - closest(b, a.frame.Position)).Magnitude <= a.radius
	elseif b.radius then
		return overlaps(b, a)
	end
	local delta = a.frame.Position - b.frame.Position
	for _, ax in separating(a, b) do
		if math.abs(delta:Dot(ax)) > proj(a, ax) + proj(b, ax) then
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
	local delta, near, far, norm = a.frame.Position - b.frame.Position, -math.huge, math.huge, V.zero
	for _, ax in separating(a, b) do
		local r, off, spd = proj(a, ax) + proj(b, ax), delta:Dot(ax), dir:Dot(ax)
		if math.abs(spd) < 1e-9 then
			if math.abs(off) > r then
				return nil, nil, nil
			end
		else
			local t0, t1, face = (-r - off) / spd, (r - off) / spd, -ax
			if t0 > t1 then
				t0, t1, face = t1, t0, ax
			end
			if t0 > near then
				near, norm = t0, face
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
