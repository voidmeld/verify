--!strict

export type Bounds = (text: string, size: number, limit: number) -> (number, number)
export type Host = { bounds: Bounds, pause: () -> () }
export type Reading = { number }
export type Capture = {
	pixelScale: number,
	tokens: { string },
	heights: { number },
	advances: { { number } },
	pairs: { { number } },
	kerns: { { number } },
	lone: { { number } },
	texts: { string },
	readings: { Reading },
}

local SIZES = 100
local COPIES = 64
local LEAD = 8
local SEPARATOR = "▣"
local GROUP = 8
local SWEEP = { 57, 23, 11 }
local EDGES = { 100, 57 }

local function tokenizer(tokens: { string }): (text: string) -> { string }
	local sorted = table.clone(tokens)
	table.sort(sorted, function(left: string, right: string): boolean
		return if #left == #right then left < right else #left > #right
	end)
	return function(text: string): { string }
		local found: { string } = {}
		local cursor = 1
		while cursor <= #text do
			local matched: string? = nil
			for _, token in sorted do
				if string.sub(text, cursor, cursor + #token - 1) == token then
					matched = token
					break
				end
			end
			assert(matched ~= nil, "a capture text needs a token for every character: " .. text)
			table.insert(found, matched)
			cursor += #matched
		end
		return found
	end
end

local function pixelScale(host: Host, tokens: { string }): number
	local smallest = math.huge
	for _, token in tokens do
		local width = host.bounds(token, 1, 0)
		if width > 0 then
			smallest = math.min(smallest, width)
		end
	end
	assert(smallest < math.huge, "the face has no measurable token at size 1")
	return smallest
end

local function capture(host: Host, tokens: { string }, texts: { string }): Capture
	assert(table.find(tokens, SEPARATOR) ~= nil, "the capture tokens need the separator " .. SEPARATOR)
	local scale = pixelScale(host, tokens)
	local function pixels(text: string, size: number): number
		host.pause()
		return math.round(host.bounds(text, size, 0) / scale)
	end
	local function sixtyFourths(text: string, size: number, copies: number?): number
		return pixels(string.rep(text, LEAD + (copies or COPIES)), size) - pixels(string.rep(text, LEAD), size)
	end
	local separator: { number } = {}
	local heights: { number } = {}
	for size = 1, SIZES do
		separator[size] = sixtyFourths(SEPARATOR, size)
		local double = sixtyFourths(SEPARATOR, size, COPIES * 2)
		assert(double == separator[size] * 2, "advances are not whole 1/64 pixels at size " .. size)
		local _, height = host.bounds("A", size, 0)
		local _, empty = host.bounds("", size, 0)
		assert(height == empty, "an empty text has another height at size " .. size)
		heights[size] = height
	end
	local advances: { { number } } = {}
	local lone: { { number } } = {}
	for index, token in tokens do
		local widths: { number } = {}
		for size = 1, SIZES do
			widths[size] = sixtyFourths(token .. SEPARATOR, size) - separator[size]
			local alone = pixels(token, size)
			if alone ~= math.round(widths[size] / COPIES) then
				table.insert(lone, { size, alone, index })
			end
		end
		advances[index] = widths
	end
	local split = tokenizer(tokens)
	local pairs: { { number } } = {}
	local kerns: { { number } } = {}
	local kinds: { [number]: number } = {}
	local kindOf: { [number]: { [number]: number } } = {}
	local adjacent: { { number } } = {}
	local function adjustment(left: number, right: number, size: number): number
		return sixtyFourths(tokens[left] .. tokens[right] .. SEPARATOR, size)
			- advances[left][size]
			- advances[right][size]
			- separator[size]
	end
	local function measured(left: number, right: number): { number }
		local values: { number } = {}
		for size = 1, SIZES do
			values[size] = adjustment(left, right, size)
		end
		return values
	end
	for left, first in tokens do
		local row: { [number]: number } = {}
		kindOf[left] = row
		for right, second in tokens do
			local joined = split(first .. second)
			if #joined ~= 2 or joined[1] ~= first then
				continue
			end
			table.insert(adjacent, { left, right })
			local value = adjustment(left, right, SIZES)
			if value == 0 then
				continue
			end
			local kind = kinds[value]
			if kind == nil then
				table.insert(kerns, measured(left, right))
				kind = #kerns
				kinds[value] = kind
			end
			row[right] = kind
		end
	end
	for start = 1, #adjacent, GROUP do
		local group = table.move(adjacent, start, math.min(start + GROUP - 1, #adjacent), 1, {})
		local parts: { string } = {}
		for _, pair in group do
			table.insert(parts, tokens[pair[1]] .. tokens[pair[2]] .. SEPARATOR)
		end
		local text = table.concat(parts)
		for _, size in SWEEP do
			local expected = 0
			for _, pair in group do
				local kind = kindOf[pair[1]][pair[2]]
				expected += advances[pair[1]][size] + advances[pair[2]][size] + separator[size]
				expected += if kind == nil then 0 else kerns[kind][size]
			end
			if sixtyFourths(text, size) ~= expected then
				for _, pair in group do
					table.insert(kerns, measured(pair[1], pair[2]))
					kindOf[pair[1]][pair[2]] = #kerns
				end
				break
			end
		end
	end
	for _, pair in adjacent do
		local kind = kindOf[pair[1]][pair[2]]
		if kind ~= nil then
			table.insert(pairs, { pair[1], pair[2], kind })
		end
	end
	for _, pair in pairs do
		for _, size in EDGES do
			local width = advances[pair[1]][size] + advances[pair[2]][size] + kerns[pair[3]][size]
			local alone = pixels(tokens[pair[1]] .. tokens[pair[2]], size)
			if alone ~= math.round(width / COPIES) then
				table.insert(lone, { size, alone, pair[1], pair[2] })
			end
		end
	end
	local readings: { Reading } = {}
	for index, text in texts do
		for size = 1, SIZES do
			local full, height = host.bounds(text, size, 0)
			host.pause()
			table.insert(readings, { index, size, 0, full, height })
			for _, share in { 0.2, 0.37, 0.5, 0.83 } do
				local limit = math.max(1, math.floor(full * share))
				local width, tall = host.bounds(text, size, limit)
				host.pause()
				table.insert(readings, { index, size, limit, width, tall })
			end
		end
	end
	return {
		pixelScale = scale,
		tokens = tokens,
		heights = heights,
		advances = advances,
		pairs = pairs,
		kerns = kerns,
		lone = lone,
		texts = texts,
		readings = readings,
	}
end

return { capture = capture, tokenizer = tokenizer, SEPARATOR = SEPARATOR, SIZES = SIZES, COPIES = COPIES }
