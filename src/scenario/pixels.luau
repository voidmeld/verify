--!strict

export type Frame = { read width: number, read height: number, read channels: number, read data: buffer | { number } }
export type Region = { read x: number, read y: number, read width: number, read height: number }
export type Options = { read region: Region?, read stride: number? }
export type Measurement = {
	samples: number,
	luma: { mean: number, min: number, max: number, p05: number, p50: number, p95: number },
	contrast: { rms: number, michelson: number, ratio: number },
	chroma: { mean: number, max: number },
	saturation: { mean: number, max: number },
	color: { r: number, g: number, b: number },
}
export type DifferenceOptions = { read region: Region?, read stride: number?, read tolerance: number? }
export type Difference = { samples: number, mean: number, max: number, changed: number, changedFraction: number }

local function linear(channel: number): number
	local value = channel / 255
	return if value <= 0.04045 then value / 12.92 else ((value + 0.055) / 1.055) ^ 2.4
end

local function luminance(r: number, g: number, b: number): number
	return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
end

local function chroma(r: number, g: number, b: number): number
	return (math.max(r, g, b) - math.min(r, g, b)) / 255
end

local function saturation(r: number, g: number, b: number): number
	local high = math.max(r, g, b)
	return if high <= 0 then 0 else (high - math.min(r, g, b)) / high
end

local function contrastRatio(first: number, second: number): number
	return (math.max(first, second) + 0.05) / (math.min(first, second) + 0.05)
end

local function whole(value: number, label: string): number
	assert(value >= 1 and value < math.huge and value % 1 == 0, label .. " must be a positive integer")
	return value
end

local function reader(frame: Frame): (offset: number) -> (number, number, number)
	local width, height = whole(frame.width, "frame width"), whole(frame.height, "frame height")
	local channels = frame.channels
	assert(channels == 3 or channels == 4, "a frame has 3 or 4 channels per pixel")
	local data = frame.data
	local expected = width * height * channels
	if type(data) == "buffer" then
		assert(
			buffer.len(data) == expected,
			("frame data holds %d bytes, expected %d"):format(buffer.len(data), expected)
		)
		return function(offset: number): (number, number, number)
			return buffer.readu8(data, offset), buffer.readu8(data, offset + 1), buffer.readu8(data, offset + 2)
		end
	end
	assert(#data == expected, ("frame data holds %d values, expected %d"):format(#data, expected))
	return function(offset: number): (number, number, number)
		local r, g, b = data[offset + 1], data[offset + 2], data[offset + 3]
		assert(
			r >= 0 and r <= 255 and g >= 0 and g <= 255 and b >= 0 and b <= 255,
			"frame values must lie between 0 and 255"
		)
		return r, g, b
	end
end

local function bounds(frame: Frame, region: Region?): (number, number, number, number)
	if region == nil then
		return 0, 0, frame.width, frame.height
	end
	local x, y = region.x, region.y
	local width, height = whole(region.width, "region width"), whole(region.height, "region height")
	assert(x >= 0 and y >= 0 and x % 1 == 0 and y % 1 == 0, "the region origin must be a nonnegative integer")
	assert(x + width <= frame.width and y + height <= frame.height, "the region must lie inside the frame")
	return x, y, width, height
end

local function visit(frame: Frame, region: Region?, stride: number?, each: (offset: number) -> ())
	local step = whole(stride or 1, "pixel stride")
	local left, top, width, height = bounds(frame, region)
	for y = top, top + height - 1, step do
		for x = left, left + width - 1, step do
			each((y * frame.width + x) * frame.channels)
		end
	end
end

local function percentile(sorted: { number }, fraction: number): number
	return sorted[math.clamp(math.ceil(#sorted * fraction), 1, #sorted)]
end

local function measure(frame: Frame, options: Options?): Measurement
	local read = reader(frame)
	local lumas: { number } = {}
	local sum, squares = 0, 0
	local chromaSum, chromaMax, saturationSum, saturationMax = 0, 0, 0, 0
	local red, green, blue = 0, 0, 0
	visit(
		frame,
		if options then options.region else nil,
		if options then options.stride else nil,
		function(offset: number)
			local r, g, b = read(offset)
			local luma = luminance(r, g, b)
			table.insert(lumas, luma)
			sum += luma
			squares += luma * luma
			local spread, depth = chroma(r, g, b), saturation(r, g, b)
			chromaSum += spread
			chromaMax = math.max(chromaMax, spread)
			saturationSum += depth
			saturationMax = math.max(saturationMax, depth)
			red += r
			green += g
			blue += b
		end
	)
	local count = #lumas
	table.sort(lumas)
	local mean = sum / count
	local low, high = lumas[1], lumas[count]
	local p05, p95 = percentile(lumas, 0.05), percentile(lumas, 0.95)
	return {
		samples = count,
		luma = { mean = mean, min = low, max = high, p05 = p05, p50 = percentile(lumas, 0.5), p95 = p95 },
		contrast = {
			rms = math.sqrt(math.max(0, squares / count - mean * mean)),
			michelson = if high + low > 0 then (high - low) / (high + low) else 0,
			ratio = contrastRatio(p95, p05),
		},
		chroma = { mean = chromaSum / count, max = chromaMax },
		saturation = { mean = saturationSum / count, max = saturationMax },
		color = { r = red / count / 255, g = green / count / 255, b = blue / count / 255 },
	}
end

local function difference(before: Frame, after: Frame, options: DifferenceOptions?): Difference
	assert(
		before.width == after.width and before.height == after.height,
		"compared frames must have the same width and height"
	)
	local first, second = reader(before), reader(after)
	local tolerance = if options and options.tolerance then options.tolerance else 0
	assert(tolerance >= 0 and tolerance < math.huge, "difference tolerance must be finite and nonnegative")
	local count, sum, largest, changed = 0, 0, 0, 0
	local scale = after.channels / before.channels
	visit(
		before,
		if options then options.region else nil,
		if options then options.stride else nil,
		function(offset: number)
			local delta = math.abs(luminance(first(offset)) - luminance(second(offset * scale)))
			count += 1
			sum += delta
			largest = math.max(largest, delta)
			if delta > tolerance then
				changed += 1
			end
		end
	)
	return { samples = count, mean = sum / count, max = largest, changed = changed, changedFraction = changed / count }
end

return table.freeze {
	luminance = luminance,
	chroma = chroma,
	saturation = saturation,
	contrastRatio = contrastRatio,
	measure = measure,
	difference = difference,
}
