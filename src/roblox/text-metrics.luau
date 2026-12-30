--!strict

local Shaper = require "./text-metrics-shaper"

export type Row = Shaper.Row
export type Face = Shaper.Face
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

type Run = Shaper.Run
type Line = { first: number, stop: number, width: number, broken: boolean }

local ELLIPSIS = "…"

local f32Slot = buffer.create(4)
local function float(value: number): number
	buffer.writef32(f32Slot, 0, value)
	return buffer.readf32(f32Slot, 0)
end

local function create(...: Face): Model
	local faces = { ... }
	local shaped = Shaper.create(faces)
	local tokens, described, runOf = shaped.tokens, shaped.described, shaped.runOf
	local spaces, ideographs = shaped.spaces, shaped.ideographs
	local unit = faces[1].unit
	local mark = assert(table.find(tokens, ELLIPSIS), "a text face needs a width for " .. ELLIPSIS)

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
	local lastRun: Run?, lastRow: Row?, lastEdges: { number } = nil, nil, {}
	local function edgesOf(run: Run, row: Row): { number }
		if run == lastRun and row == lastRow then
			return lastEdges
		end
		local count = run.count
		local edges: { number } = table.create(count + 1, 0)
		local pairs, advances, adjustments = run.pairs, row.advances, row.adjustments
		local kerned = next(pairs) ~= nil
		local total = 0
		for at, index in run.indices do
			if kerned then
				local pair = pairs[at]
				if pair ~= nil then
					total += adjustments[pair]
				end
			end
			edges[at] = math.floor(total * unit + 0.5)
			if index ~= 0 then
				total += advances[index]
			end
		end
		edges[count + 1] = math.floor(total * unit + 0.5)
		if count > 0 then
			lastRun, lastRow, lastEdges = run, row, edges
		end
		return edges
	end

	local function spaceAt(run: Run, at: number): boolean
		local index = run.indices[at]
		return index ~= 0 and described[index].space
	end
	local function trimmed(run: Run, edges: { number }, first: number, stop: number): number
		local indices = run.indices
		while stop > first and (spaces[indices[stop - 1]] or edges[stop] == edges[stop - 1]) do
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
		local indices, origin, skips = run.indices, edges[first], limit > 0
		for at = first, if limit == 0 then first - 1 else stop - 1 do
			local index = indices[at]
			if skips and spaces[index] then
				continue
			end
			if at > first and (spaces[indices[at - 1]] or ideographs[index]) then
				chance = at
			end
			if edges[at + 1] - origin <= limit then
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
				chance, origin = nil, edges[start]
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
		local function before(at: number, spaces: boolean): number
			while at > first and spaceAt(run, at - 1) == spaces do
				at -= 1
			end
			return at
		end
		local close = before(stop, false)
		local open = before(close, true)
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

return table.freeze { create = create, seam = Shaper.seam, SEAM = Shaper.SEAM }
