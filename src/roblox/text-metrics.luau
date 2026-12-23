--!strict

export type Row = { advances: { number }, adjustments: { number }, height: number }
export type Face = { tokens: { string }, pairs: { { number } }, sizes: { Row }, unit: number, swapped: { string }? }
export type Shape = { whole: boolean, ink: number }
export type Model = {
	read height: (size: number, lines: number?, spacing: number?) -> number,
	read wrap: (text: string, size: number, limit: number) -> (number, number, Shape),
	read fit: (text: string, size: number, limit: number) -> (number, number),
	read truncate: (
		text: string,
		size: number,
		limit: number,
		lines: number,
		mode: string,
		wrapped: boolean
	) -> (number, number?),
	read clip: (text: string, size: number, limit: number, lines: number) -> (number, number),
}

type Script = "Latin" | "Ideographic"
type Token = { script: Script?, leads: boolean, space: boolean, ideograph: boolean, capital: boolean }
type Run = { count: number, indices: { number }, pairs: { [number]: number } }
type Shaper = {
	read swapped: { [number]: boolean },
	read matching: (text: string, cursor: number, script: Script?) -> number?,
	read pairs: { [number]: { [number]: number } },
}
type Line = { first: number, stop: number, width: number, broken: boolean }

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
local SEAM = "\xFF"
local REMEMBERED = 4096
local LONGEST = 10922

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

local function isCapital(codepoint: number): boolean
	return codepoint <= 0x5A or codepoint >= 0xC0 and codepoint <= 0xDE or codepoint >= 0x100 and codepoint % 2 == 0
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
	return {
		script = script,
		leads = leads,
		space = token == " ",
		ideograph = script == "Ideographic",
		capital = script == "Latin" and isCapital(utf8.codepoint(token)),
	}
end

local f32Slot = buffer.create(4)
local function float(value: number): number
	buffer.writef32(f32Slot, 0, value)
	return buffer.readf32(f32Slot, 0)
end

local function seam(face: number): string
	return SEAM .. string.char(face)
end

local function shaper(face: Face, described: { Token }, tokenBase: number, pairBase: number): Shaper
	local starting: { [number]: { number } } = {}
	for index, token in face.tokens do
		local first = string.byte(token, 1)
		local entries = starting[first]
		if entries == nil then
			entries = {}
			starting[first] = entries
		end
		table.insert(entries, index)
	end
	for _, entries in starting do
		table.sort(entries, function(left: number, right: number): boolean
			return #face.tokens[left] > #face.tokens[right]
		end)
	end
	local pairs: { [number]: { [number]: number } } = {}
	for index, pair in face.pairs do
		local row = pairs[tokenBase + pair[1]] or {}
		row[tokenBase + pair[2]] = pairBase + index
		pairs[tokenBase + pair[1]] = row
	end
	local swapped: { [number]: boolean } = {}
	for _, token in face.swapped or {} do
		swapped[tokenBase + assert(table.find(face.tokens, token), "a face swaps a character that it does not hold")] =
			true
	end
	return {
		pairs = pairs,
		swapped = swapped,
		matching = function(text: string, cursor: number, script: Script?): number?
			local entries = starting[string.byte(text, cursor)]
			if entries == nil then
				return nil
			end
			for _, index in entries do
				local token, facts = face.tokens[index], described[tokenBase + index]
				if not facts.leads and facts.script ~= script then
					continue
				end
				if #token == 1 or string.sub(text, cursor, cursor + #token - 1) == token then
					return tokenBase + index
				end
			end
			return nil
		end,
	}
end

local function create(...: Face): Model
	local faces = { ... }
	local tokens: { string }, described: { Token }, shapers: { Shaper } = {}, {}, {}
	local pairCount = 0
	for index, face in faces do
		local base = #tokens
		for _, token in face.tokens do
			table.insert(tokens, token)
			table.insert(described, describe(token))
		end
		shapers[index] = shaper(face, described, base, pairCount)
		pairCount += #face.pairs
	end
	local unit = faces[1].unit
	local mark = assert(table.find(tokens, ELLIPSIS), "a text face needs a width for " .. ELLIPSIS)

	local function refuse(text: string, cursor: number): never
		local decoded, code = pcall(utf8.codepoint, text, cursor, cursor)
		error(
			if decoded
				then ("unsupported_text_metrics: character U+%04X at byte %d"):format(code, cursor)
				else ("unsupported_text_metrics: byte 0x%02X at byte %d is not valid UTF-8"):format(
					string.byte(text, cursor),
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
		local capitals = 0
		local shaped = shapers[1]
		while cursor <= #text do
			if string.sub(text, cursor, cursor) == SEAM then
				previous, script, capitals = nil, nil, 0
				shaped = shapers[string.byte(text, cursor + 1)]
				cursor += 2
				continue
			end
			count += 1
			if string.sub(text, cursor, cursor) == "\n" then
				indices[count] = 0
				previous, script, capitals = nil, nil, 0
				cursor += 1
				continue
			end
			local index = shaped.matching(text, cursor, script) or refuse(text, cursor)
			local own = described[index].script
			if previous ~= nil and (own == nil or own == script) then
				local row = shaped.pairs[previous]
				adjusted[count] = if row == nil then nil else row[index]
			end
			indices[count] = index
			previous, script = index, own or script
			cursor += #tokens[index]
			if shaped.swapped[index] and capitals > 0 then
				local after = shaped.matching(text, cursor, script)
				if capitals > 1 or after ~= nil and described[after].capital then
					error(
						`unsupported_text_metrics: {tokens[index]} among capital letters, which the font draws wider`,
						0
					)
				end
			end
			capitals = if described[index].capital then capitals + 1 else 0
		end
		if count > LONGEST then
			error(`unsupported_text_metrics: a text of {count} characters; the engine stops after {LONGEST}`, 0)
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
	local rows: { [number]: Row } = {}
	local function rowOf(size: number): Row
		if size ~= size then
			error("unsupported_text_metrics: a text size that is not a number", 0)
		end
		local at = math.clamp(math.floor(size), 1, 100)
		local known = rows[at]
		if known ~= nil then
			return known
		end
		local row = assert(faces[1].sizes[at], "the text face has no row for this size")
		if #faces > 1 then
			local advances, adjustments = table.clone(row.advances), table.clone(row.adjustments)
			for index = 2, #faces do
				local other = faces[index].sizes[at]
				table.move(other.advances, 1, #other.advances, #advances + 1, advances)
				table.move(other.adjustments, 1, #other.adjustments, #adjustments + 1, adjustments)
			end
			row = { advances = advances, adjustments = adjustments, height = row.height }
		end
		rows[at] = row
		return row
	end
	local function pixels(units: number): number
		return math.floor(units * unit + 0.5)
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
			if limit == 0 or limit > 0 and spaceAt(run, at) then
				continue
			end
			if at > first and breaksBefore(run, at) then
				chance = at
			end
			if edges[at + 1] - edges[start] <= limit then
				continue
			end
			if at == first then
				table.insert(lines, { first = first, stop = first, width = 0, broken = true })
			elseif at > start then
				if chance ~= nil and edges[at + 1] - edges[chance] <= limit then
					local width = edges[trimmed(run, edges, start, chance)] - edges[start]
					table.insert(lines, { first = start, stop = chance, width = width, broken = true })
					start = chance
				else
					table.insert(lines, { first = start, stop = at, width = edges[at] - edges[start], broken = true })
					start = at
				end
				chance = nil
			end
		end
		local width = edges[stop] - edges[start]
		if stop > run.count and limit > 0 and width > limit then
			local ink = trimmed(run, edges, start, stop)
			local shown = edges[ink] - edges[start]
			width = if ink > start and shown <= limit then shown else width
		end
		table.insert(lines, { first = start, stop = stop, width = width, broken = false })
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

	local function splitsWord(run: Run, line: Line): boolean
		return line.broken and line.stop > line.first and not breaksBefore(run, line.stop)
	end
	local function wrap(text: string, size: number, limit: number): (number, number, Shape)
		local run = runOf(text)
		local edges = edgesOf(run, rowOf(size))
		local lines = linesOf(run, edges, limit)
		local whole, ink = true, 0
		for _, line in lines do
			whole = whole and not splitsWord(run, line)
			ink = math.max(ink, edges[trimmed(run, edges, line.first, line.stop)] - edges[line.first])
		end
		return widest(lines, #lines), #lines, { whole = whole, ink = ink }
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
	local function wordEndsAt(run: Run, at: number): boolean
		return not spaceAt(run, at - 1) and (spaceAt(run, at) or described[run.indices[at]].ideograph)
	end
	local function extent(run: Run, row: Row, first: number, stop: number): number
		local total = 0
		for at = first, stop - 1 do
			local pair = if at > first then run.pairs[at] else nil
			total += row.advances[run.indices[at]] + (if pair ~= nil then row.adjustments[pair] else 0)
		end
		return total * unit
	end
	local function uncertain(reason: string): never
		error("unsupported_text_metrics: TextTruncate " .. reason, 0)
	end
	local function cut(
		run: Run,
		row: Row,
		edges: { number },
		first: number,
		stop: number,
		limit: number,
		mode: string,
		wrapped: boolean
	): (number, number)
		local dots = pixels(row.advances[mark])
		local best = first
		local word: number? = nil
		for at = first + 1, stop do
			if edges[at] - edges[first] + dots <= limit then
				best = at
				word = if at < stop and wordEndsAt(run, at) then at else word
			end
		end
		if best == first then
			if spaceAt(run, first) then
				uncertain "on a line that starts with a space and has no room for it and the ellipsis"
			elseif first == 1 or run.indices[first - 1] == 0 then
				return if dots <= limit then dots else 0, first
			elseif utf8.len(tokens[run.indices[first]]) ~= 1 then
				uncertain "on a line that starts with a ligature wider than its room"
			end
			return edges[first + 1] - edges[first], first
		end
		if mode == "AtEnd" then
			local ellipsis = row.advances[mark] * unit
			if word == nil then
				local lead = if spaceAt(run, first) then first + 1 else first
				if spaceAt(run, lead) then
					uncertain "AtEnd on a line that starts with several spaces where no whole word fits"
				elseif best < stop and math.floor(extent(run, row, lead, best + 1) + 0.5) <= dots then
					return dots, first
				end
			else
				local width = extent(run, row, first, word)
				local near = false
				local whole = 2 * width >= extent(run, row, first, best)
				if best < stop and edges[best + 1] - edges[first] > limit and not spaceAt(run, best - 1) then
					near = whole ~= (word - first >= best - word)
				elseif wrapped then
					local reach = (width + ellipsis) / limit
					near, whole = math.abs(reach - 0.5) < 0.03, reach >= 0.5
				else
					local natural = best
					while natural < stop and edges[natural + 1] - edges[first] <= limit do
						natural += 1
					end
					local reach = (width + ellipsis) / (extent(run, row, first, natural) + 0.3 * ellipsis)
					near, whole = math.abs(reach - 0.514) < 0.004, reach >= 0.514
				end
				if near then
					uncertain "AtEnd where the last whole word ends near the middle of the line"
				elseif whole then
					return edges[word] - edges[first] + dots, word
				end
			end
		elseif best < stop and spaceAt(run, best) then
			while best < stop and spaceAt(run, best) do
				best += 1
			end
			return edges[best] - edges[first], best
		end
		return edges[best] - edges[first] + dots, best
	end
	local function paragraphEnd(run: Run, at: number): number
		while at <= run.count and run.indices[at] ~= 0 do
			at += 1
		end
		return at
	end
	local function tears(run: Run, line: Line): boolean
		return line.broken and line.stop > line.first and not spaceAt(run, line.stop - 1)
	end
	local function truncate(
		text: string,
		size: number,
		limit: number,
		count: number,
		mode: string,
		wrapped: boolean
	): (number, number?)
		local run, row = runOf(text), rowOf(size)
		local edges = edgesOf(run, row)
		local lines = linesOf(run, edges, if wrapped then limit else 0)
		local last: number? = nil
		local torn = false
		for index, line in lines do
			local over = line.width > limit
			if over and wrapped and line.stop <= run.count and spaceAt(run, line.stop - 1) then
				uncertain "with TextWrapped where a character wider than the label comes before a space"
			elseif over or wrapped and index >= count and line.broken then
				if torn and not over and tears(run, line) then
					uncertain "with TextWrapped after an earlier line that also ends without a space"
				end
				last = index
				break
			end
			torn = line.broken and (torn or tears(run, line))
		end
		if last == nil then
			return widest(lines, #lines), nil
		end
		local line = lines[last]
		local shown, reached = line.width, line.stop
		if not wrapped or line.width <= limit then
			shown, reached = cut(run, row, edges, line.first, paragraphEnd(run, line.stop), limit, mode, wrapped)
		end
		if wrapped then
			local ink = trimmed(run, edges, line.first, line.stop)
			if ink < line.stop and reached < ink then
				shown = if mode == "AtEnd" then line.width else edges[line.stop] - edges[line.first]
			end
		end
		return math.max(widest(lines, last - 1), shown), if wrapped and last > count + 1 then nil else last
	end
	local function clip(text: string, size: number, limit: number, count: number): (number, number)
		local run, row = runOf(text), rowOf(size)
		local edges = edgesOf(run, row)
		local lines = linesOf(run, edges, 0)
		local dots = pixels(row.advances[mark])
		local width = 0
		for index, line in lines do
			local below = index > count
			if
				below
				and (
					line.stop == line.first
					or line.width > limit and edges[line.first + 1] - edges[line.first] + dots > limit
				)
			then
				error("unsupported_text_metrics: TextTruncate with RichText above an empty line that is out of view", 0)
			end
			local stop = line.stop
			while edges[stop] - edges[line.first] > limit do
				stop -= 1
			end
			width = math.max(width, edges[stop] - edges[line.first])
			if below or stop < line.stop then
				return width, math.min(index, count)
			end
		end
		return width, #lines
	end
	local function height(size: number, lines: number?, spacing: number?): number
		local strut = rowOf(size).height
		local step, last = float(strut * float(spacing or 1)), 0
		for _ = 2, lines or 1 do
			last = float(last + step)
		end
		return float(last + strut)
	end
	return table.freeze { height = height, wrap = wrap, fit = fit, truncate = truncate, clip = clip }
end

return table.freeze { create = create, seam = seam, SEAM = SEAM }
