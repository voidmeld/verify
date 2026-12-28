--!strict

local Pixels = require "../scenario/pixels"

export type Plane = { read width: number, read height: number, read stride: number, read luma: buffer }
export type Point = { read x: number, read y: number }

local LINEAR: { number } = {}
for level = 0, 255 do
	LINEAR[level + 1] = Pixels.luminance(level, level, level)
end

local function whole(value: number, label: string)
	assert(value >= 1 and value < math.huge and value % 1 == 0, label .. " must be a positive integer")
end

local function plane(width: number, height: number, luma: buffer, stride: number?): Plane
	whole(width, "plane width")
	whole(height, "plane height")
	local step = stride or width
	whole(step, "plane stride")
	assert(step >= width, "plane stride must cover the width")
	local expected = step * (height - 1) + width
	assert(
		buffer.len(luma) >= expected,
		("plane data holds %d bytes, expected at least %d"):format(buffer.len(luma), expected)
	)
	return { width = width, height = height, stride = step, luma = luma }
end

local function parsePgm(bytes: string): Plane?
	local header, columns, rows = string.match(bytes, "^(P5%s+(%d+)%s+(%d+)%s+255%s)")
	local width, height = tonumber(columns), tonumber(rows)
	if header == nil or width == nil or height == nil or width < 1 or height < 1 then
		return nil
	elseif #bytes - #header ~= width * height then
		return nil
	end
	return plane(width, height, buffer.fromstring(string.sub(bytes, #header + 1)))
end

local function fromFrame(frame: Pixels.Frame): Plane
	whole(frame.width, "frame width")
	whole(frame.height, "frame height")
	local channels, data = frame.channels, frame.data
	assert(channels == 3 or channels == 4, "a frame has 3 or 4 channels per pixel")
	local count = frame.width * frame.height
	local held = if type(data) == "buffer" then buffer.len(data) else #data
	assert(held == count * channels, ("frame data holds %d values, expected %d"):format(held, count * channels))
	local read: (index: number) -> number
	if type(data) == "buffer" then
		read = function(index: number): number
			return buffer.readu8(data, index)
		end
	else
		read = function(index: number): number
			return data[index + 1]
		end
	end
	local luma = buffer.create(count)
	for index = 0, count - 1 do
		local at = index * channels
		local value = 0.2126 * read(at) + 0.7152 * read(at + 1) + 0.0722 * read(at + 2)
		assert(value >= 0 and value <= 255, "frame values must lie between 0 and 255")
		buffer.writeu8(luma, index, math.floor(value + 0.5))
	end
	return plane(frame.width, frame.height, luma)
end

local function linear(level: number): number
	return LINEAR[level + 1] or Pixels.luminance(level, level, level)
end

local function at(source: Plane, x: number, y: number): number
	local column = math.clamp(math.floor(x), 0, source.width - 1)
	local row = math.clamp(math.floor(y), 0, source.height - 1)
	return buffer.readu8(source.luma, row * source.stride + column)
end

local function patch(source: Plane, center: Point, size: number): { level: number, luminance: number }?
	whole(size, "patch size")
	local left, top = math.floor(center.x - size / 2), math.floor(center.y - size / 2)
	if not (left >= 0 and top >= 0 and left + size <= source.width and top + size <= source.height) then
		return nil
	end
	local level, luminance = 0, 0
	for row = top, top + size - 1 do
		for column = left, left + size - 1 do
			local value = buffer.readu8(source.luma, row * source.stride + column)
			level += value
			luminance += LINEAR[value + 1]
		end
	end
	return { level = level / (size * size), luminance = luminance / (size * size) }
end

local function histogram(source: Plane): { number }
	local counts = table.create(256, 0)
	for row = 0, source.height - 1 do
		local start = row * source.stride
		for column = start, start + source.width - 1 do
			counts[buffer.readu8(source.luma, column) + 1] += 1
		end
	end
	return counts
end

local function quantile(counts: { number }, share: number): number
	assert(share >= 0 and share <= 1, "a quantile share must lie between 0 and 1")
	local total = 0
	for _, count in counts do
		total += count
	end
	local running = 0
	for index, count in counts do
		running += count
		if running > 0 and running >= total * share then
			return index - 1
		end
	end
	error("an empty histogram has no quantile", 0)
end

local function step(before: buffer, after: buffer): number
	local length = buffer.len(after)
	assert(length > 0 and buffer.len(before) == length, "compared luma frames must have the same nonzero size")
	local sum = 0
	for index = 0, length - 1 do
		sum += math.abs(buffer.readu8(after, index) - buffer.readu8(before, index))
	end
	return sum / length
end

return table.freeze {
	plane = plane,
	parsePgm = parsePgm,
	fromFrame = fromFrame,
	linear = linear,
	at = at,
	patch = patch,
	histogram = histogram,
	quantile = quantile,
	step = step,
}
