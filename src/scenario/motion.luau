--!strict

export type Point3 = { read X: number, read Y: number, read Z: number }
export type Sample = { read time: number, read position: Point3 }
export type Contact = { read time: number, read position: Point3, read planted: boolean }
export type Span = { samples: number, min: number, max: number, range: number }
export type Range = {
	samples: number,
	min: { X: number, Y: number, Z: number },
	max: { X: number, Y: number, Z: number },
	extent: { X: number, Y: number, Z: number },
	travel: number,
	displacement: number,
}
export type Series = { samples: number, mean: number, max: number, rms: number }
export type Smoothness = { samples: number, duration: number, speed: Series, acceleration: Series, jerk: Series }
export type FootSlide = {
	samples: number,
	plantedSamples: number,
	plantedSeconds: number,
	contacts: number,
	slide: number,
	maxContactSlide: number,
	maxStep: number,
	lift: number,
}
type Vector = { time: number, x: number, y: number, z: number }

local function finite(v: number, label: string): number
	assert(v == v and math.abs(v) < math.huge, label .. " must be finite")
	return v
end

local function point(v: Point3): (number, number, number)
	return finite(v.X, "position X"), finite(v.Y, "position Y"), finite(v.Z, "position Z")
end

local function distance(a: Point3, b: Point3): number
	local dx, dy, dz = b.X - a.X, b.Y - a.Y, b.Z - a.Z
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function span(values: { number }): Span
	if #values == 0 then
		return { samples = 0, min = 0, max = 0, range = 0 }
	end
	local low, high = math.huge, -math.huge
	for _, v in values do
		finite(v, "span value")
		low, high = math.min(low, v), math.max(high, v)
	end
	return { samples = #values, min = low, max = high, range = high - low }
end

local function range(points: { Point3 }): Range
	local count = #points
	if count == 0 then
		return {
			samples = 0,
			min = { X = 0, Y = 0, Z = 0 },
			max = { X = 0, Y = 0, Z = 0 },
			extent = { X = 0, Y = 0, Z = 0 },
			travel = 0,
			displacement = 0,
		}
	end
	local minX: number, minY: number, minZ: number = math.huge, math.huge, math.huge
	local maxX: number, maxY: number, maxZ: number = -math.huge, -math.huge, -math.huge
	local travel = 0
	for index, v in points do
		local x, y, z = point(v)
		minX = math.min(minX, x)
		minY = math.min(minY, y)
		minZ = math.min(minZ, z)
		maxX = math.max(maxX, x)
		maxY = math.max(maxY, y)
		maxZ = math.max(maxZ, z)
		if index > 1 then
			travel += distance(points[index - 1], v)
		end
	end
	return {
		samples = count,
		min = { X = minX, Y = minY, Z = minZ },
		max = { X = maxX, Y = maxY, Z = maxZ },
		extent = { X = maxX - minX, Y = maxY - minY, Z = maxZ - minZ },
		travel = travel,
		displacement = distance(points[1], points[count]),
	}
end

local function derive(rows: { Vector }): { Vector }
	local out: { Vector } = {}
	for i = 2, #rows do
		local a, b = rows[i - 1], rows[i]
		local dt = b.time - a.time
		out[i - 1] = { time = (a.time + b.time) / 2, x = (b.x - a.x) / dt, y = (b.y - a.y) / dt, z = (b.z - a.z) / dt }
	end
	return out
end

local function magnitudes(rows: { Vector }): Series
	local count = #rows
	if count == 0 then
		return { samples = 0, mean = 0, max = 0, rms = 0 }
	end
	local sum, squares, largest = 0, 0, 0
	for _, r in rows do
		local sq = r.x * r.x + r.y * r.y + r.z * r.z
		local size = math.sqrt(sq)
		sum, squares, largest = sum + size, squares + sq, math.max(largest, size)
	end
	return { samples = count, mean = sum / count, max = largest, rms = math.sqrt(squares / count) }
end

local function ordered(t: number, prev: number?): number
	finite(t, "sample time")
	assert(prev == nil or t > prev, "sample times must increase")
	return t
end

local function smoothness(samples: { Sample }): Smoothness
	local positions: { Vector } = {}
	local prev: number? = nil
	for i, s in samples do
		local x, y, z = point(s.position)
		prev = ordered(s.time, prev)
		positions[i] = { time = s.time, x = x, y = y, z = z }
	end
	local velocity = derive(positions)
	local accel = derive(velocity)
	local count = #positions
	return {
		samples = count,
		duration = if count > 1 then positions[count].time - positions[1].time else 0,
		speed = magnitudes(velocity),
		acceleration = magnitudes(accel),
		jerk = magnitudes(derive(accel)),
	}
end

local function footSlide(samples: { Contact }): FootSlide
	local r: FootSlide = {
		samples = #samples,
		plantedSamples = 0,
		plantedSeconds = 0,
		contacts = 0,
		slide = 0,
		maxContactSlide = 0,
		maxStep = 0,
		lift = 0,
	}
	local prev: Contact?, prevTime: number?, contactSlide = nil, nil, 0
	for _, s in samples do
		point(s.position)
		prevTime = ordered(s.time, prevTime)
		if s.planted then
			r.plantedSamples += 1
			if prev ~= nil and prev.planted then
				local dx, dz = s.position.X - prev.position.X, s.position.Z - prev.position.Z
				local step = math.sqrt(dx * dx + dz * dz)
				r.slide += step
				contactSlide += step
				r.maxStep, r.maxContactSlide = math.max(r.maxStep, step), math.max(r.maxContactSlide, contactSlide)
				r.plantedSeconds += s.time - prev.time
				r.lift = math.max(r.lift, math.abs(s.position.Y - prev.position.Y))
			else
				r.contacts += 1
				contactSlide = 0
			end
		end
		prev = s
	end
	return r
end

return table.freeze { span = span, range = range, smoothness = smoothness, footSlide = footSlide }
