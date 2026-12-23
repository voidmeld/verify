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

local SRGB: { [number]: number } = {}
for i = 0, 255 do
	local v = i / 255
	SRGB[i] = if v <= 0.04045 then v / 12.92 else ((v + 0.055) / 1.055) ^ 2.4
end

local function linear(c: number): number
	local cached = SRGB[c]
	if cached ~= nil then
		return cached
	end
	local v = c / 255
	return if v <= 0.04045 then v / 12.92 else ((v + 0.055) / 1.055) ^ 2.4
end

local function luminance(r: number, g: number, b: number): number
	return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
end

local function chroma(r: number, g: number, b: number): number
	return (math.max(r, g, b) - math.min(r, g, b)) / 255
end

local function saturation(r: number, g: number, b: number): number
	local hi = math.max(r, g, b)
	return if hi <= 0 then 0 else (hi - math.min(r, g, b)) / hi
end

local function contrastRatio(a: number, b: number): number
	return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05)
end

local function whole(v: number, label: string): number
	assert(v >= 1 and v < math.huge and v % 1 == 0, label .. " must be a positive integer")
	return v
end

local function reader(frame: Frame): (offset: number) -> (number, number, number)
	local w, h, ch = whole(frame.width, "frame width"), whole(frame.height, "frame height"), frame.channels
	assert(ch == 3 or ch == 4, "a frame has 3 or 4 channels per pixel")
	local data, expected = frame.data, w * h * ch
	if type(data) == "buffer" then
		assert(
			buffer.len(data) == expected,
			("frame data holds %d bytes, expected %d"):format(buffer.len(data), expected)
		)
		return function(o: number): (number, number, number)
			return buffer.readu8(data, o), buffer.readu8(data, o + 1), buffer.readu8(data, o + 2)
		end
	end
	assert(#data == expected, ("frame data holds %d values, expected %d"):format(#data, expected))
	return function(o: number): (number, number, number)
		local r, g, b = data[o + 1], data[o + 2], data[o + 3]
		assert(
			r >= 0 and r <= 255 and g >= 0 and g <= 255 and b >= 0 and b <= 255,
			"frame values must lie between 0 and 255"
		)
		return r, g, b
	end
end

local function visit(frame: Frame, region: Region?, stride: number?, each: (offset: number) -> ())
	local step = whole(stride or 1, "pixel stride")
	local left = if region ~= nil then region.x else 0
	local top = if region ~= nil then region.y else 0
	local width = if region ~= nil then whole(region.width, "region width") else frame.width
	local height = if region ~= nil then whole(region.height, "region height") else frame.height
	if region ~= nil then
		assert(
			left >= 0 and top >= 0 and left % 1 == 0 and top % 1 == 0,
			"the region origin must be a nonnegative integer"
		)
		assert(left + width <= frame.width and top + height <= frame.height, "the region must lie inside the frame")
	end
	local fw, fc = frame.width, frame.channels
	for y = top, top + height - 1, step do
		local row = y * fw
		for x = left, left + width - 1, step do
			each((row + x) * fc)
		end
	end
end

local function pct(sorted: { number }, f: number): number
	return sorted[math.clamp(math.ceil(#sorted * f), 1, #sorted)]
end

local function measure(frame: Frame, options: Options?): Measurement
	local read = reader(frame)
	local lumas: { number } = {}
	local count, sum, sq, cSum, cMax, sSum, sMax, red, green, blue = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
	visit(frame, if options then options.region else nil, if options then options.stride else nil, function(o: number)
		local r, g, b = read(o)
		local luma = luminance(r, g, b)
		count += 1
		lumas[count] = luma
		sum, sq = sum + luma, sq + luma * luma
		local hi, lo = math.max(r, g, b), math.min(r, g, b)
		local sp, dp = (hi - lo) / 255, if hi <= 0 then 0 else (hi - lo) / hi
		cSum, cMax, sSum, sMax = cSum + sp, math.max(cMax, sp), sSum + dp, math.max(sMax, dp)
		red, green, blue = red + r, green + g, blue + b
	end)
	table.sort(lumas)
	local mean, low, high, p05, p95 = sum / count, lumas[1], lumas[count], pct(lumas, 0.05), pct(lumas, 0.95)
	return {
		samples = count,
		luma = { mean = mean, min = low, max = high, p05 = p05, p50 = pct(lumas, 0.5), p95 = p95 },
		contrast = {
			rms = math.sqrt(math.max(0, sq / count - mean * mean)),
			michelson = if high + low > 0 then (high - low) / (high + low) else 0,
			ratio = contrastRatio(p95, p05),
		},
		chroma = { mean = cSum / count, max = cMax },
		saturation = { mean = sSum / count, max = sMax },
		color = { r = red / count / 255, g = green / count / 255, b = blue / count / 255 },
	}
end

local function difference(before: Frame, after: Frame, options: DifferenceOptions?): Difference
	assert(
		before.width == after.width and before.height == after.height,
		"compared frames must have the same width and height"
	)
	local first, second = reader(before), reader(after)
	local tol = if options and options.tolerance then options.tolerance else 0
	assert(tol >= 0 and tol < math.huge, "difference tolerance must be finite and nonnegative")
	local count, sum, largest, changed, scale = 0, 0, 0, 0, after.channels / before.channels
	visit(before, if options then options.region else nil, if options then options.stride else nil, function(o: number)
		local d = math.abs(luminance(first(o)) - luminance(second(o * scale)))
		count += 1
		sum, largest = sum + d, math.max(largest, d)
		if d > tol then
			changed += 1
		end
	end)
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
