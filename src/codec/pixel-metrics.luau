--!strict

local ControlTarget = require "../core/control-target"
local Luminance = require "./frame-luminance"
local Pixels = require "../scenario/pixels"

type Plane = Luminance.Plane
type Point = Luminance.Point
export type Band = { share: number, centre: number }
export type LitPair = { read surface: string, read lit: Point, read shadow: Point }
export type LitReading = { count: number, median: number, lowest: number }
export type TextOptions = { read ring: number?, read inkShare: number? }
export type SilhouetteOptions = {
	read dark: number?,
	read bright: number?,
	read minimumPixels: number?,
	read region: ControlTarget.Rect?,
}
export type Opening = { span: number, x: number, y: number, area: number }
export type Silhouette = {
	area: number,
	detached: number,
	gap: number,
	enclosed: number,
	openings: { Opening },
}
export type FlashOptions = { read step: number?, read dark: number? }
type Blob = { count: number, edge: { number }, open: boolean }

local BLACK = 1 / 255 / 12.92

local function valueBand(source: Plane, halfWidth: number?): Band
	local half = halfWidth or 25
	assert(half >= 0 and half <= 255 and half % 1 == 0, "a value band half width must be an integer from 0 to 255")
	local counts = Luminance.histogram(source)
	local best, centre = 0, 0
	for middle = 0, 255 do
		local sum = 0
		for level = math.max(0, middle - half), math.min(255, middle + half) do
			sum += counts[level + 1]
		end
		if sum > best then
			best, centre = sum, middle
		end
	end
	return { share = best / (source.width * source.height), centre = centre }
end

local function signature(source: Plane, bins: number?): { number }
	local count = bins or 16
	assert(count >= 1 and count <= 256 and count % 1 == 0, "signature bins must be an integer from 1 to 256")
	local shares = table.create(count, 0)
	local total = source.width * source.height
	for index, held in Luminance.histogram(source) do
		shares[math.floor((index - 1) * count / 256) + 1] += held / total
	end
	return shares
end

local function signatureDistance(first: { number }, second: { number }): number
	assert(#first > 0 and #first == #second, "compared signatures must have the same nonzero length")
	local carried, distance = 0, 0
	for index, share in first do
		carried += share - second[index]
		distance += math.abs(carried) * 256 / #first
	end
	return distance
end

local function patchContrast(source: Plane, first: Point, second: Point, size: number): number?
	local one, two = Luminance.patch(source, first, size), Luminance.patch(source, second, size)
	return if one ~= nil and two ~= nil then Pixels.contrastRatio(one.luminance, two.luminance) else nil
end

local function textContrast(source: Plane, box: ControlTarget.Rect, ink: number, options: TextOptions?): number?
	local settings: TextOptions = options or {}
	local ring, share = settings.ring or 6, settings.inkShare or 0.03
	assert(ring >= 1 and ring % 1 == 0, "a text ring must be a positive integer")
	assert(share > 0 and share <= 1, "a text ink share must lie above 0 and at most 1")
	local left, top = math.floor(box.x), math.floor(box.y)
	local right, bottom = math.ceil(box.x + box.width), math.ceil(box.y + box.height)
	if left < 0 or top < 0 or right > source.width or bottom > source.height then
		return nil
	elseif right - left < 2 or bottom - top < 2 then
		return nil
	end
	local inside: { number } = {}
	local around, count = 0, 0
	for y = math.max(0, top - ring), math.min(source.height, bottom + ring) - 1 do
		for x = math.max(0, left - ring), math.min(source.width, right + ring) - 1 do
			local level = buffer.readu8(source.luma, y * source.stride + x)
			if x >= left and x < right and y >= top and y < bottom then
				inside[#inside + 1] = level
			else
				around += level
				count += 1
			end
		end
	end
	if count == 0 then
		return nil
	end
	around /= count
	table.sort(inside)
	local slot = math.max(1, math.ceil(#inside * share))
	local drawn = if ink >= around then inside[#inside - slot + 1] else inside[slot]
	return Pixels.contrastRatio(Luminance.linear(drawn), Luminance.linear(around))
end

local function litShadowRatio(source: Plane, lit: Point, shadow: Point, size: number): number?
	local bright, dark = Luminance.patch(source, lit, size), Luminance.patch(source, shadow, size)
	return if bright ~= nil and dark ~= nil then bright.luminance / math.max(dark.luminance, BLACK) else nil
end

local function litShadow(source: Plane, pairs: { LitPair }, size: number): { [string]: LitReading }
	local ratios: { [string]: { number } } = {}
	for _, pair in pairs do
		local ratio = litShadowRatio(source, pair.lit, pair.shadow, size)
		if ratio ~= nil then
			local held = ratios[pair.surface] or {}
			ratios[pair.surface] = held
			held[#held + 1] = ratio
		end
	end
	local readings: { [string]: LitReading } = {}
	for surface, held in ratios do
		table.sort(held)
		readings[surface] = { count = #held, median = held[math.ceil(#held / 2)], lowest = held[1] }
	end
	return readings
end

local function blobs(grid: buffer, width: number, height: number, least: number, minimum: number): { Blob }
	local around = { -1, 1, -width, width, -width - 1, -width + 1, width - 1, width + 1 }
	local seen = buffer.create(width * height)
	local found: { Blob } = {}
	for start = 0, width * height - 1 do
		if buffer.readu8(grid, start) < least or buffer.readu8(seen, start) ~= 0 then
			continue
		end
		local queue, edge: { number }, open = { start }, {}, false
		buffer.writeu8(seen, start, 1)
		local head = 1
		while head <= #queue do
			local index = queue[head]
			head += 1
			local boundary = false
			for _, offset in around do
				local near = index + offset
				local mark = buffer.readu8(grid, near)
				if mark == 0 then
					open, boundary = true, true
				elseif mark >= least and buffer.readu8(seen, near) == 0 then
					buffer.writeu8(seen, near, 1)
					queue[#queue + 1] = near
				end
			end
			if boundary then
				edge[#edge + 1] = index
			end
		end
		if #queue >= minimum then
			found[#found + 1] = { count = #queue, edge = edge, open = open }
		end
	end
	table.sort(found, function(a: Blob, b: Blob): boolean
		return a.count > b.count
	end)
	return found
end

local function apart(first: Blob, second: Blob, width: number): number
	local best = math.huge
	for _, one in first.edge do
		for _, two in second.edge do
			best = math.min(best, (one % width - two % width) ^ 2 + (one // width - two // width) ^ 2)
		end
	end
	return math.max(0, math.round(math.sqrt(best)) - 1)
end

local function widest(cells: { number }, width: number): Opening
	table.sort(cells)
	local best: Opening = { span = 0, x = 0, y = 0, area = #cells }
	local from = 1
	for at, cell in cells do
		if cells[at + 1] ~= cell + 1 then
			local span = at - from + 1
			if span > best.span then
				best.span, best.x, best.y = span, cells[from] % width, cell // width
			end
			from = at + 1
		end
	end
	return best
end

local function openings(grid: buffer, width: number, height: number, minimum: number): { Opening }
	local seen = buffer.create(width * height)
	local around = { -1, 1, -width, width }
	local found: { Opening } = {}
	for start = 0, width * height - 1 do
		if buffer.readu8(grid, start) ~= 0 or buffer.readu8(seen, start) ~= 0 then
			continue
		end
		local queue = { start }
		buffer.writeu8(seen, start, 1)
		local head = 1
		while head <= #queue do
			local index = queue[head]
			head += 1
			for _, offset in around do
				local near = index + offset
				if
					near >= 0
					and near < width * height
					and buffer.readu8(grid, near) + buffer.readu8(seen, near) == 0
				then
					buffer.writeu8(seen, near, 1)
					queue[#queue + 1] = near
				end
			end
		end
		if start ~= 0 and #queue >= minimum then
			found[#found + 1] = widest(queue, width)
		end
	end
	table.sort(found, function(a: Opening, b: Opening): boolean
		return if a.span ~= b.span then a.span > b.span elseif a.y ~= b.y then a.y < b.y else a.x < b.x
	end)
	return found
end

local function silhouette(source: Plane, options: SilhouetteOptions?): Silhouette?
	local settings: SilhouetteOptions = options or {}
	local dark, bright, minimum = settings.dark or 65, settings.bright or 195, settings.minimumPixels or 9
	assert(dark >= 0 and bright <= 255 and dark < bright, "silhouette levels must satisfy 0 <= dark < bright <= 255")
	assert(minimum >= 1 and minimum % 1 == 0, "silhouette minimumPixels must be a positive integer")
	local region = settings.region or { x = 0, y = 0, width = source.width, height = source.height }
	assert(
		region.x >= 0
			and region.y >= 0
			and region.width >= 1
			and region.height >= 1
			and (region.x % 1 + region.y % 1 + region.width % 1 + region.height % 1) == 0
			and region.x + region.width <= source.width
			and region.y + region.height <= source.height,
		"the silhouette region must be whole pixels inside the plane"
	)
	local width, height = region.width + 2, region.height + 2
	local grid = buffer.create(width * height)
	for y = 0, region.height - 1 do
		for x = 0, region.width - 1 do
			local level = buffer.readu8(source.luma, (region.y + y) * source.stride + region.x + x)
			if level < dark or level > bright then
				if x == 0 or y == 0 or x == region.width - 1 or y == region.height - 1 then
					return nil
				end
				buffer.writeu8(grid, (y + 1) * width + x + 1, if level < dark then 1 else 2)
			end
		end
	end
	local parts = blobs(grid, width, height, 1, minimum)
	local main = parts[1]
	if main == nil then
		return nil
	end
	local reading: Silhouette = { area = main.count, detached = #parts - 1, gap = 0, enclosed = 0, openings = {} }
	for index = 2, #parts do
		reading.gap = math.max(reading.gap, apart(parts[index], main, width))
	end
	for _, body in blobs(grid, width, height, 2, minimum) do
		if not body.open then
			reading.enclosed = math.max(reading.enclosed, body.count)
		end
	end
	for _, opening in openings(grid, width, height, minimum) do
		opening.x += region.x - 1
		opening.y += region.y - 1
		reading.openings[#reading.openings + 1] = opening
	end
	return reading
end

local function flashes(levels: { number }, framesPerSecond: number, options: FlashOptions?): number
	assert(framesPerSecond > 0 and framesPerSecond < math.huge, "a flash rate needs positive frames per second")
	local settings: FlashOptions = options or {}
	local change, dark = settings.step or 0.1, settings.dark or 0.8
	assert(change > 0, "a flash step must be positive")
	local turns: { number } = {}
	local first = levels[1] or 0
	local low, high, lowAt, highAt = first, first, 1, 1
	local rising: boolean? = nil
	for index, level in levels do
		if rising ~= false and level >= high then
			high, highAt = level, index
		end
		if rising ~= true and level <= low then
			low, lowAt = level, index
		end
		if rising ~= false and high - level >= change and level < dark then
			turns[#turns + 1] = highAt
			rising, low, lowAt = false, level, index
		elseif rising ~= true and level - low >= change and low < dark then
			turns[#turns + 1] = lowAt
			rising, high, highAt = true, level, index
		end
	end
	if rising ~= nil then
		turns[#turns + 1] = if rising then highAt else lowAt
	end
	local most, tail = 0, 1
	for index, at in turns do
		while at - turns[tail] > framesPerSecond do
			tail += 1
		end
		most = math.max(most, (index - tail) // 2)
	end
	return most
end

return table.freeze {
	valueBand = valueBand,
	signature = signature,
	signatureDistance = signatureDistance,
	patchContrast = patchContrast,
	textContrast = textContrast,
	litShadowRatio = litShadowRatio,
	litShadow = litShadow,
	silhouette = silhouette,
	flashes = flashes,
}
