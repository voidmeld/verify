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

local function finite(value: number, label: string): number
	assert(value == value and math.abs(value) < math.huge, label .. " must be finite")
	return value
end

local function point(value: Point3): (number, number, number)
	return finite(value.X, "position X"), finite(value.Y, "position Y"), finite(value.Z, "position Z")
end

local function distance(from: Point3, to: Point3): number
	local dx, dy, dz = to.X - from.X, to.Y - from.Y, to.Z - from.Z
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function span(values: { number }): Span
	if #values == 0 then
		return { samples = 0, min = 0, max = 0, range = 0 }
	end
	local low, high = math.huge, -math.huge
	for _, value in values do
		finite(value, "span value")
		low, high = math.min(low, value), math.max(high, value)
	end
	return { samples = #values, min = low, max = high, range = high - low }
end

local function range(points: { Point3 }): Range
	local count = #points
	if count == 0 then
		local zero = { X = 0, Y = 0, Z = 0 }
		return {
			samples = 0,
			min = zero,
			max = table.clone(zero),
			extent = table.clone(zero),
			travel = 0,
			displacement = 0,
		}
	end
	local low = { X = math.huge, Y = math.huge, Z = math.huge }
	local high = { X = -math.huge, Y = -math.huge, Z = -math.huge }
	local travel = 0
	for index, value in points do
		local x, y, z = point(value)
		low.X, low.Y, low.Z = math.min(low.X, x), math.min(low.Y, y), math.min(low.Z, z)
		high.X, high.Y, high.Z = math.max(high.X, x), math.max(high.Y, y), math.max(high.Z, z)
		if index > 1 then
			travel += distance(points[index - 1], value)
		end
	end
	return {
		samples = count,
		min = low,
		max = high,
		extent = { X = high.X - low.X, Y = high.Y - low.Y, Z = high.Z - low.Z },
		travel = travel,
		displacement = distance(points[1], points[count]),
	}
end

type Vector = { time: number, x: number, y: number, z: number }

local function derive(rows: { Vector }): { Vector }
	local out: { Vector } = {}
	for index = 2, #rows do
		local from, to = rows[index - 1], rows[index]
		local dt = to.time - from.time
		table.insert(out, {
			time = (from.time + to.time) / 2,
			x = (to.x - from.x) / dt,
			y = (to.y - from.y) / dt,
			z = (to.z - from.z) / dt,
		})
	end
	return out
end

local function magnitudes(rows: { Vector }): Series
	local count = #rows
	if count == 0 then
		return { samples = 0, mean = 0, max = 0, rms = 0 }
	end
	local sum, squares, largest = 0, 0, 0
	for _, row in rows do
		local size = math.sqrt(row.x * row.x + row.y * row.y + row.z * row.z)
		sum += size
		squares += size * size
		largest = math.max(largest, size)
	end
	return { samples = count, mean = sum / count, max = largest, rms = math.sqrt(squares / count) }
end

local function ordered(time: number, previous: number?): number
	finite(time, "sample time")
	assert(previous == nil or time > previous, "sample times must increase")
	return time
end

local function smoothness(samples: { Sample }): Smoothness
	local positions: { Vector } = {}
	local previous: number? = nil
	for _, sample in samples do
		local x, y, z = point(sample.position)
		previous = ordered(sample.time, previous)
		table.insert(positions, { time = sample.time, x = x, y = y, z = z })
	end
	local velocity = derive(positions)
	local acceleration = derive(velocity)
	local count = #positions
	return {
		samples = count,
		duration = if count > 1 then positions[count].time - positions[1].time else 0,
		speed = magnitudes(velocity),
		acceleration = magnitudes(acceleration),
		jerk = magnitudes(derive(acceleration)),
	}
end

local function footSlide(samples: { Contact }): FootSlide
	local result: FootSlide = {
		samples = #samples,
		plantedSamples = 0,
		plantedSeconds = 0,
		contacts = 0,
		slide = 0,
		maxContactSlide = 0,
		maxStep = 0,
		lift = 0,
	}
	local previous: Contact? = nil
	local previousTime: number? = nil
	local contactSlide = 0
	for _, sample in samples do
		point(sample.position)
		previousTime = ordered(sample.time, previousTime)
		if sample.planted then
			result.plantedSamples += 1
			if previous ~= nil and previous.planted then
				local dx, dz = sample.position.X - previous.position.X, sample.position.Z - previous.position.Z
				local step = math.sqrt(dx * dx + dz * dz)
				result.slide += step
				contactSlide += step
				result.maxStep = math.max(result.maxStep, step)
				result.maxContactSlide = math.max(result.maxContactSlide, contactSlide)
				result.plantedSeconds += sample.time - previous.time
				result.lift = math.max(result.lift, math.abs(sample.position.Y - previous.position.Y))
			else
				result.contacts += 1
				contactSlide = 0
			end
		end
		previous = sample
	end
	return result
end

return table.freeze { span = span, range = range, smoothness = smoothness, footSlide = footSlide }
