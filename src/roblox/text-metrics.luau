--!strict

export type Row = {
	advances: { number },
	adjustments: { number },
	starts: { number }?,
	ends: { number }?,
	height: number?,
}
export type Face = {
	tokens: { string },
	pairs: { { number } },
	sizes: { Row },
	unit: number?,
	pixelScale: number?,
	measurements: { [string]: { number } }?,
	measurementHeights: { number }?,
	rounding: string?,
}
export type Model = {
	read width: (text: string, size: number) -> number,
	read fit: (text: string, size: number, limit: number) -> (number, number),
	read height: (size: number, lines: number?, spacing: number?, text: string?) -> number,
	read wrap: (text: string, size: number, limit: number, trimOversized: boolean?) -> (number, number),
	read truncate: (
		text: string,
		size: number,
		limit: number,
		lines: number,
		mode: string,
		wrapped: boolean
	) -> number?,
}

local ACCENTED = {}
for _, letter in
	{
		"é",
		"á",
		"í",
		"ó",
		"ú",
		"ñ",
		"ü",
		"ö",
		"ä",
		"ç",
		"è",
		"à",
		"ê",
		"ô",
		"ë",
		"ß",
		"É",
		"ð",
		"ĝ",
		"ş",
		"Ş",
		"ţ",
		"þ",
		"ṽ",
		"ĥ",
	}
do
	ACCENTED[letter] = true
end

local function letter(token: string): boolean
	return token:match "%a" ~= nil or ACCENTED[token] == true
end

local function create(face: Face): Model
	assert(face.rounding == nil or face.rounding == "nearest", "unsupported text metric rounding")
	local nearest = face.rounding == "nearest"
	local raster = if nearest then math.round else math.ceil
	local unit = face.unit or 1
	local pixelScale = face.pixelScale or 1
	assert(pixelScale > 0 and pixelScale < math.huge, "invalid text metric pixel scale")
	local slot = buffer.create(4)
	local function rounded(value: number): number
		buffer.writef32(slot, 0, value)
		return buffer.readf32(slot, 0)
	end
	local function scaled(pixels: number): number
		return rounded(pixels * pixelScale)
	end
	local indices: { [string]: number } = {}
	local sequences: { [string]: { string } } = {}
	for index, token in face.tokens do
		indices[token] = index
		local first = token:sub(1, 1)
		local entries = sequences[first] or {}
		table.insert(entries, token)
		sequences[first] = entries
	end
	for _, entries in sequences do
		table.sort(entries, function(left: string, right: string): boolean
			return #left > #right
		end)
	end
	local pairs: { [number]: { [number]: number } } = {}
	for index, pair in face.pairs do
		local row = pairs[pair[1]] or {}
		row[pair[2]] = index
		pairs[pair[1]] = row
	end
	local measured: { [number]: { [string]: number } } = {}
	local measuredCount = 0
	local exact: (string, number) -> number
	local function remembered(text: string, size: number): number
		local bySize = measured[size]
		local known = if bySize then bySize[text] else nil
		if known ~= nil then
			return known
		end
		if measuredCount >= 8192 then
			table.clear(measured)
			measuredCount = 0
		end
		local value = exact(text, size)
		local entries = measured[size] or {}
		measured[size] = entries
		entries[text] = value
		measuredCount += 1
		return value
	end
	type Pen =
		{ cursor: number, total: number, first: number?, previous: number?, latin: boolean, latinBoundary: number }
	local function newPen(start: number): Pen
		return { cursor = start, total = 0, latin = false, latinBoundary = 0 }
	end
	local function advance(pen: Pen, text: string, stop: number, row: Row, stable: boolean): boolean
		while pen.cursor <= stop do
			local cursor = pen.cursor
			local token: string? = nil
			local entries: { string } = sequences[text:sub(cursor, cursor)] or {}
			for _, sequence in entries do
				local last = cursor + #sequence - 1
				if (stable or last <= stop) and text:sub(cursor, last) == sequence then
					if last > stop then
						return false
					end
					token = sequence
					break
				end
			end
			if token == nil then
				local ok, code = pcall(utf8.codepoint, text, cursor, cursor)
				error(
					string.format(
						"unsupported_text_metrics: character U+%04X at byte %d",
						if ok then code else string.byte(text, cursor),
						cursor
					),
					0
				)
			end
			local matched = assert(token)
			local index = indices[matched]
			pen.first = pen.first or index
			local previous = pen.previous
			pen.total += row.advances[index] * unit
			local startsLatin = not nearest and not pen.latin and letter(matched)
			if startsLatin and previous and row.starts then
				pen.latinBoundary = row.starts[index] + (if row.ends then row.ends[previous] else 0)
			end
			if previous and not startsLatin then
				local adjustments = pairs[previous]
				local pair = if adjustments then adjustments[index] else nil
				if pair then
					pen.total += row.adjustments[pair] * unit
				end
			end
			pen.latin = pen.latin or startsLatin
			pen.previous = index
			pen.cursor += #matched
		end
		return true
	end
	local function extent(pen: Pen, row: Row): number
		local first, previous = pen.first, pen.previous
		return pen.total
			+ (if first and row.starts then row.starts[first] else 0)
			+ pen.latinBoundary
			+ (if previous and row.ends then row.ends[previous] else 0)
			- (if previous and row.starts and letter(face.tokens[previous]) then row.starts[previous] else 0)
	end
	function exact(text: string, size: number): number
		local row = assert(face.sizes[math.clamp(math.floor(size), 1, 100)])
		local pen = newPen(1)
		advance(pen, text, #text, row, false)
		return extent(pen, row)
	end
	local function prefixes(text: string, size: number, start: number): (number) -> number
		local row = assert(face.sizes[math.clamp(math.floor(size), 1, 100)])
		local pen = newPen(start)
		return function(stop)
			if stop < pen.cursor - 1 then
				pen = newPen(start)
			end
			if advance(pen, text, stop, row, true) then
				return extent(pen, row)
			end
			local partial = table.clone(pen)
			advance(partial, text, stop, row, false)
			return extent(partial, row)
		end
	end
	local measuredLengths: { [number]: boolean } = {}
	if face.measurements then
		for text in face.measurements do
			measuredLengths[#text] = true
		end
	end
	local function rendered(text: string, size: number, start: number, stop: number, raw: (number) -> number): number
		if measuredLengths[stop - start + 1] and face.measurements then
			local widths = face.measurements[text:sub(start, stop)]
			if widths then
				return widths[math.clamp(math.floor(size), 1, 100)]
			end
		end
		return scaled(raster(raw(stop)))
	end
	local function width(text: string, size: number): number
		local widths = if face.measurements then face.measurements[text] else nil
		if widths then
			return widths[math.clamp(math.floor(size), 1, 100)]
		end
		return scaled(raster(remembered(text, size)))
	end
	local function fit(text: string, size: number, limit: number): (number, number)
		local maximum, count = 0, 0
		for _, paragraph in string.split(text, "\n") do
			local measured = width(paragraph, size)
			if measured > limit then
				local _, gap = paragraph:match "^(.*[^ ])( +)[^ ]*$"
				if gap then
					local compact = scaled(math.ceil(remembered(paragraph, size) - remembered(gap, size)))
					if compact <= limit then
						measured = compact
					end
				end
			end
			maximum = math.max(maximum, measured)
			count += 1
		end
		return maximum, count
	end
	local function wrap(text: string, size: number, limit: number, trimOversized: boolean?): (number, number)
		local maximum, count = 0, 0
		for _, paragraph in string.split(text, "\n") do
			if limit <= 0 then
				maximum = math.max(maximum, width(paragraph, size))
				count += 1
				continue
			end
			local lineStart = 1
			local lineEnd = #(paragraph:match "^ *" or "")
			local lastInk = 0
			local lineRaw = prefixes(paragraph, size, lineStart)
			local wholeRaw = prefixes(paragraph, size, 1)
			local function lineWidth(stop: number): number
				if nearest and lineStart > 1 then
					return scaled(raster(wholeRaw(stop)) - raster(wholeRaw(lineStart - 1)))
				end
				return rendered(paragraph, size, lineStart, stop, lineRaw)
			end
			local advanceWidth: number? = nil
			local contentWidth: number? = nil
			local started = false
			local function finish(trim: boolean)
				local measured = advanceWidth or lineWidth(lineEnd)
				if
					lastInk >= lineStart
					and lastInk < lineEnd
					and (trim or measured > limit and lineWidth(lastInk) <= limit)
				then
					measured = contentWidth or lineWidth(lastInk)
				end
				maximum = math.max(maximum, measured)
				count += 1
				started = true
			end
			local function restart(start: number)
				lineStart, lineEnd, lastInk = start, start - 1, start - 1
				lineRaw = prefixes(paragraph, size, start)
				advanceWidth, contentWidth = nil, nil
			end
			local cursor = lineEnd + 1
			while cursor <= #paragraph do
				local word, spaces = paragraph:match("^([^ ]+)( *)", cursor)
				assert(word and spaces)
				local wordEnd = cursor + #word - 1
				local spaceEnd = wordEnd + #spaces
				if width(word, size) > limit then
					if lineEnd >= lineStart then
						finish(trimOversized == true)
						restart(cursor)
					end
					advanceWidth = 0
					contentWidth = nil
					local function position(stop: number, following: string?): number
						if stop == 0 then
							return 0
						end
						return if following
							then scaled(raster(wholeRaw(stop + #following) - remembered(following, size)))
							else rendered(paragraph, size, 1, stop, wholeRaw)
					end
					local previousWidth = position(cursor - 1, utf8.char(utf8.codepoint(word)))
					for at, codepoint in utf8.codes(word) do
						local character = utf8.char(codepoint)
						local nextByte = at + #character
						local following = if nextByte <= #word
							then utf8.char(utf8.codepoint(word, nextByte))
							elseif #spaces > 0 then " "
							else nil
						local stop = cursor + nextByte - 2
						local nextWidth = position(stop, following)
						local delta = nextWidth - previousWidth
						if advanceWidth + delta > limit and (lineEnd >= lineStart or not started) then
							finish(false)
							restart(cursor + at - 1)
							advanceWidth = 0
						end
						lineEnd, lastInk = stop, stop
						advanceWidth += delta
						previousWidth = nextWidth
					end
					contentWidth = if #spaces > 0 then advanceWidth else nil
					lineEnd = spaceEnd
					advanceWidth += rendered(paragraph, size, 1, spaceEnd, wholeRaw) - previousWidth
				else
					local prior = if advanceWidth then lineWidth(lineEnd) else 0
					local natural = lineWidth(wordEnd)
					local joined = if advanceWidth then advanceWidth + natural - prior else natural
					if lineEnd >= lineStart and joined > limit then
						finish(true)
						restart(cursor)
					end
					if advanceWidth ~= nil then
						contentWidth = if #spaces > 0 then joined else nil
						advanceWidth += lineWidth(spaceEnd) - prior
					end
					lineEnd, lastInk = spaceEnd, wordEnd
				end
				cursor = spaceEnd + 1
			end
			finish(false)
		end
		return maximum, count
	end
	local function cut(text: string, size: number, limit: number, mode: string): number?
		local mark = remembered("…", size)
		local raw = prefixes(text, size, 1)
		local function shown(advance: number): number
			return scaled(math.ceil(advance) + math.ceil(mark))
		end
		if mode == "AtEnd" then
			local best: number? = nil
			for stop in text:gmatch "[^ ]() +" do
				local candidate = shown(raw(stop - 1))
				if candidate <= limit then
					best = candidate
				end
			end
			if best and best >= limit / 2 then
				return best
			end
		end
		local bestAt, bestWidth = 0, 0
		for at, codepoint in utf8.codes(text) do
			if at == 1 then
				continue
			end
			local following = utf8.char(codepoint)
			local candidate = shown(raw(at + #following - 1) - remembered(following, size))
			if candidate <= limit then
				bestAt, bestWidth = at, candidate
			end
		end
		if bestAt > 0 then
			if mode == "SplitWord" then
				local _, stop = text:find("^ +", bestAt)
				if stop then
					return rendered(text, size, 1, stop, raw)
				end
			end
			return bestWidth
		end
		return if mark * pixelScale <= limit then shown(0) else 0
	end
	local function truncate(
		text: string,
		size: number,
		limit: number,
		lines: number,
		mode: string,
		wrapped: boolean
	): number?
		if text:find "\n" or lines < 1 then
			error("unsupported_text_metrics: truncated multi-paragraph text", 0)
		end
		if not wrapped then
			return cut(text, size, limit, mode)
		end
		local kept: { string } = {}
		local line = text:match "^ *" or ""
		local cursor = #line + 1
		local rest = 1
		while lines > 1 and cursor <= #text do
			local word, spaces = text:match("^([^ ]+)( *)", cursor)
			assert(word and spaces)
			if width(word, size) > limit then
				error("unsupported_text_metrics: word exceeds wrap width", 0)
			end
			if line ~= "" and width(line .. word, size) > limit then
				table.insert(kept, (line:gsub(" +$", "")))
				if #kept == lines - 1 then
					rest = cursor
					break
				end
				line = ""
			end
			line ..= word .. spaces
			cursor += #word + #spaces
		end
		if #kept < lines - 1 or rest == 1 and lines > 1 then
			return nil
		end
		local remainder = text:sub(rest)
		local last = cut(remainder, size, limit, mode)
		if last == nil then
			return nil
		end
		local natural = remainder:match "^ *" or ""
		for word, spaces in remainder:gmatch "([^ ]+)( *)" do
			if width(natural .. word, size) > limit then
				break
			end
			natural ..= word .. assert(spaces)
		end
		if mode == "AtEnd" or width(natural, size) > limit then
			natural = natural:gsub(" +$", "")
		end
		last = math.max(last, width(natural, size))
		local widest = last
		for _, entry in kept do
			widest = math.max(widest, width(entry, size))
		end
		return widest
	end
	local function height(size: number, lines: number?, spacing: number?, text: string?): number
		local index = math.clamp(math.floor(size), 1, 100)
		if text and face.measurements and face.measurements[text] and face.measurementHeights then
			local strut = face.measurementHeights[index]
			local total, step = strut, rounded(strut * rounded(spacing or 1))
			for _ = 2, lines or 1 do
				total = rounded(total + step)
			end
			return total
		end
		local strut = face.sizes[index].height or index
		if lines == nil then
			return strut
		end
		local pixels = math.round(strut / pixelScale)
		local step = rounded(pixels * rounded(spacing or 1))
		local total = pixels
		for _ = 2, lines do
			total = rounded(total + step)
		end
		return scaled(total)
	end
	return table.freeze { width = width, fit = fit, wrap = wrap, height = height, truncate = truncate }
end

return table.freeze { create = create }
