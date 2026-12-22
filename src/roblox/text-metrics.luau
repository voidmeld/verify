--!strict

export type Row = { advances: { number }, adjustments: { number }, height: number }
export type Face = { tokens: { string }, pairs: { { number } }, sizes: { Row }, unit: number }
export type Model = {
	read height: (size: number, lines: number?, spacing: number?) -> number,
	read wrap: (text: string, size: number, limit: number) -> (number, number),
	read fit: (text: string, size: number, limit: number) -> (number, number),
	read truncate: (
		text: string,
		size: number,
		limit: number,
		lines: number,
		mode: string,
		wrapped: boolean
	) -> number,
}

type Script = "Latin" | "Ideographic"
type Token = { script: Script?, leads: boolean, space: boolean, ideograph: boolean }
type Run = { count: number, indices: { number }, pairs: { [number]: number } }
type Line = { first: number, stop: number, width: number }

local LATIN = {
	{ 0x41, 0x5A },
	{ 0x61, 0x7A },
	{ 0xAA, 0xAA },
	{ 0xBA, 0xBA },
	{ 0xC0, 0xD6 },
	{ 0xD8, 0xF6 },
	{ 0xF8, 0x2B8 },
	{ 0x1E00, 0x1EFF },
}
local IDEOGRAPHIC = { { 0x3041, 0x30FF }, { 0x3400, 0x9FFF } }
local ELLIPSIS = "…"
local REMEMBERED = 4096

local function within(ranges: { { number } }, codepoint: number): boolean
	for _, range in ranges do
		if codepoint >= range[1] and codepoint <= range[2] then
			return true
		end
	end
	return false
end

local function scriptOf(codepoint: number): Script?
	return if within(LATIN, codepoint) then "Latin" elseif within(IDEOGRAPHIC, codepoint) then "Ideographic" else nil
end

local function describe(token: string): Token
	local script: Script? = nil
	local leads = true
	for at, codepoint in utf8.codes(token) do
		script = scriptOf(codepoint)
		if script ~= nil then
			leads = at == 1
			break
		end
	end
	return { script = script, leads = leads, space = token == " ", ideograph = script == "Ideographic" }
end

local function float(value: number): number
	local slot = buffer.create(4)
	buffer.writef32(slot, 0, value)
	return buffer.readf32(slot, 0)
end

local function create(face: Face): Model
	local described: { Token } = {}
	local starting: { [string]: { number } } = {}
	for index, token in face.tokens do
		described[index] = describe(token)
		local first = string.sub(token, 1, 1)
		local entries = starting[first] or {}
		table.insert(entries, index)
		starting[first] = entries
	end
	for _, entries in starting do
		table.sort(entries, function(left: number, right: number): boolean
			return #face.tokens[left] > #face.tokens[right]
		end)
	end
	local pairs: { [number]: { [number]: number } } = {}
	for index, pair in face.pairs do
		local row = pairs[pair[1]] or {}
		row[pair[2]] = index
		pairs[pair[1]] = row
	end
	local mark = assert(table.find(face.tokens, ELLIPSIS), "a text face needs a width for " .. ELLIPSIS)

	local function matching(text: string, cursor: number, script: Script?): number?
		for _, index in starting[string.sub(text, cursor, cursor)] or {} do
			local token, facts = face.tokens[index], described[index]
			if not facts.leads and facts.script ~= script then
				continue
			end
			if string.sub(text, cursor, cursor + #token - 1) == token then
				return index
			end
		end
		return nil
	end
	local function refuse(text: string, cursor: number): never
		local decoded, code = pcall(utf8.codepoint, text, cursor, cursor)
		error(
			("unsupported_text_metrics: character U+%04X at byte %d"):format(
				if decoded then code else string.byte(text, cursor),
				cursor
			),
			0
		)
	end
	local runs: { [string]: Run } = {}
	local remembered = 0
	local function runOf(text: string): Run
		local known = runs[text]
		if known ~= nil then
			return known
		end
		local indices: { number }, adjusted: { [number]: number } = {}, {}
		local cursor, count = 1, 0
		local previous: number?, script: Script? = nil, nil
		while cursor <= #text do
			count += 1
			if string.sub(text, cursor, cursor) == "\n" then
				indices[count] = 0
				previous, script = nil, nil
				cursor += 1
				continue
			end
			local index = matching(text, cursor, script) or refuse(text, cursor)
			local own = described[index].script
			if previous ~= nil and (own == nil or own == script) then
				local row = pairs[previous]
				adjusted[count] = if row == nil then nil else row[index]
			end
			indices[count] = index
			previous, script = index, own or script
			cursor += #face.tokens[index]
		end
		if remembered >= REMEMBERED then
			table.clear(runs)
			remembered = 0
		end
		local run: Run = { count = count, indices = indices, pairs = adjusted }
		runs[text] = run
		remembered += 1
		return run
	end
	local function rowOf(size: number): Row
		return assert(face.sizes[math.clamp(math.floor(size), 1, 100)], "the text face has no row for this size")
	end
	local function pixels(units: number): number
		return math.floor(units * face.unit + 0.5)
	end
	local function edgesOf(run: Run, row: Row): { number }
		local edges: { number } = table.create(run.count + 1, 0)
		local total = 0
		for at, index in run.indices do
			local pair = run.pairs[at]
			if pair ~= nil then
				total += row.adjustments[pair]
			end
			edges[at] = pixels(total)
			if index ~= 0 then
				total += row.advances[index]
			end
		end
		edges[run.count + 1] = pixels(total)
		return edges
	end

	local function spaceAt(run: Run, at: number): boolean
		local index = run.indices[at]
		return index ~= 0 and described[index].space
	end
	local function trimmed(run: Run, edges: { number }, first: number, stop: number): number
		while stop > first and (spaceAt(run, stop - 1) or edges[stop] == edges[stop - 1]) do
			stop -= 1
		end
		return stop
	end
	local function breaksBefore(run: Run, at: number): boolean
		return spaceAt(run, at - 1) or described[run.indices[at]].ideograph
	end
	local function paragraph(run: Run, edges: { number }, first: number, stop: number, limit: number, lines: { Line })
		local start = first
		local chance: number? = nil
		for at = first, stop - 1 do
			if limit <= 0 or spaceAt(run, at) then
				continue
			end
			if at > first and breaksBefore(run, at) then
				chance = at
			end
			if edges[at + 1] - edges[start] <= limit then
				continue
			end
			if at == first then
				table.insert(lines, { first = first, stop = first, width = 0 })
			elseif at > start then
				if chance ~= nil and chance > start and edges[at + 1] - edges[chance] <= limit then
					local width = edges[trimmed(run, edges, start, chance)] - edges[start]
					table.insert(lines, { first = start, stop = chance, width = width })
					start = chance
				else
					table.insert(lines, { first = start, stop = at, width = edges[at] - edges[start] })
					start = at
				end
				chance = nil
			end
		end
		local width = edges[stop] - edges[start]
		if limit > 0 and width > limit then
			local ink = trimmed(run, edges, start, stop)
			local shown = edges[ink] - edges[start]
			width = if ink > start and shown <= limit then shown else width
		end
		table.insert(lines, { first = start, stop = stop, width = width })
	end
	local function linesOf(run: Run, edges: { number }, limit: number): { Line }
		local lines: { Line } = {}
		local first = 1
		for at = 1, run.count do
			if run.indices[at] == 0 then
				paragraph(run, edges, first, at, limit, lines)
				first = at + 1
			end
		end
		paragraph(run, edges, first, run.count + 1, limit, lines)
		return lines
	end
	local function widest(lines: { Line }, count: number): number
		local width = 0
		for index = 1, count do
			width = math.max(width, lines[index].width)
		end
		return width
	end

	local function wrap(text: string, size: number, limit: number): (number, number)
		local run = runOf(text)
		local lines = linesOf(run, edgesOf(run, rowOf(size)), limit)
		return widest(lines, #lines), #lines
	end
	local function compact(run: Run, edges: { number }, first: number, stop: number): number
		local close = stop
		while close > first and not spaceAt(run, close - 1) do
			close -= 1
		end
		local open = close
		while open > first and spaceAt(run, open - 1) do
			open -= 1
		end
		local gap = if open > first then edges[close] - edges[open] else 0
		return edges[stop] - edges[first] - gap
	end
	local function fit(text: string, size: number, limit: number): (number, number)
		local run = runOf(text)
		local edges = edgesOf(run, rowOf(size))
		local lines = linesOf(run, edges, 0)
		for _, line in lines do
			if line.width > limit then
				local width = compact(run, edges, line.first, line.stop)
				line.width = if width <= limit then width else line.width
			end
		end
		return widest(lines, #lines), #lines
	end
	local function cut(
		run: Run,
		edges: { number },
		first: number,
		stop: number,
		limit: number,
		mode: string,
		dots: number
	)
		local best = first
		local word: number? = nil
		for at = first + 1, stop do
			local shown = edges[at] - edges[first] + dots
			if shown > limit then
				continue
			end
			best = at
			if at < stop and spaceAt(run, at) and not spaceAt(run, at - 1) then
				word = shown
			end
		end
		if mode == "AtEnd" and word ~= nil and word >= limit / 2 then
			return word
		elseif best == first then
			return if dots <= limit then dots else 0
		elseif mode == "SplitWord" and best < stop and spaceAt(run, best) then
			while best < stop and spaceAt(run, best) do
				best += 1
			end
			return edges[best] - edges[first]
		end
		return edges[best] - edges[first] + dots
	end
	local function truncate(
		text: string,
		size: number,
		limit: number,
		count: number,
		mode: string,
		wrapped: boolean
	): number
		local run, row = runOf(text), rowOf(size)
		local edges, dots = edgesOf(run, row), pixels(row.advances[mark])
		if not wrapped then
			return cut(run, edges, 1, run.count + 1, limit, mode, dots)
		end
		local lines = linesOf(run, edges, limit)
		if count >= #lines then
			return widest(lines, #lines)
		end
		local last = lines[count]
		local shown = cut(run, edges, last.first, run.count + 1, limit, mode, dots)
		local natural = edges[last.stop] - edges[last.first]
		if mode == "AtEnd" or natural > limit then
			natural = last.width
		end
		return math.max(widest(lines, count - 1), shown, natural)
	end
	local function height(size: number, lines: number?, spacing: number?): number
		local strut = rowOf(size).height
		local step, last = float(strut * float(spacing or 1)), 0
		for _ = 2, lines or 1 do
			last = float(last + step)
		end
		return float(last + strut)
	end
	return table.freeze { height = height, wrap = wrap, fit = fit, truncate = truncate }
end

return table.freeze { create = create }
