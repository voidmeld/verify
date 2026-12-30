--!strict

export type Row = { advances: { number }, adjustments: { number }, height: number }
export type Face = { tokens: { string }, pairs: { { number } }, sizes: { Row }, unit: number, swapped: { string }? }
type Script = "Latin" | "Ideographic"
export type Token = { script: Script?, leads: boolean, space: boolean, ideograph: boolean, capital: boolean }
export type Run = { count: number, indices: { number }, pairs: { [number]: number } }
type Matcher = {
	read swapped: { [number]: boolean },
	read matching: (text: string, cursor: number, script: Script?) -> number?,
	read pairs: { [number]: { [number]: number } },
}
type Candidate = { index: number, token: string, length: number, leads: boolean, script: Script? }
export type Shaper = {
	read tokens: { string },
	read described: { Token },
	read spaces: { [number]: boolean },
	read ideographs: { [number]: boolean },
	read runOf: (text: string) -> Run,
}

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
local SEAM = "\xFF"
local SEAM_BYTE, NEWLINE = 0xFF, 0x0A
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

local function seam(face: number): string
	return SEAM .. string.char(face)
end

local function matcher(face: Face, described: { Token }, tokenBase: number, pairBase: number): Matcher
	local starting: { [number]: { Candidate } } = {}
	for index, token in face.tokens do
		local first = string.byte(token, 1)
		local entries = starting[first] or {}
		starting[first] = entries
		local facts = described[tokenBase + index]
		table.insert(entries, {
			index = tokenBase + index,
			token = token,
			length = #token,
			leads = facts.leads,
			script = facts.script,
		})
	end
	for _, entries in starting do
		table.sort(entries, function(left: Candidate, right: Candidate): boolean
			return left.length > right.length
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
			for _, entry in entries do
				if not entry.leads and entry.script ~= script then
					continue
				end
				local length = entry.length
				if length == 1 or string.sub(text, cursor, cursor + length - 1) == entry.token then
					return entry.index
				end
			end
			return nil
		end,
	}
end

local function create(faces: { Face }): Shaper
	local tokens: { string }, described: { Token }, matchers: { Matcher } = {}, {}, {}
	local spaces: { [number]: boolean }, ideographs: { [number]: boolean } = { [0] = false }, { [0] = false }
	local pairCount = 0
	for index, face in faces do
		local base = #tokens
		for _, token in face.tokens do
			table.insert(tokens, token)
			local facts = describe(token)
			table.insert(described, facts)
			spaces[#described], ideographs[#described] = facts.space, facts.ideograph
		end
		matchers[index] = matcher(face, described, base, pairCount)
		pairCount += #face.pairs
	end
	local function refuse(text: string, cursor: number): never
		local decoded, code = pcall(utf8.codepoint, text, cursor, cursor)
		local detail = if decoded
			then ("character U+%04X at byte %d"):format(code, cursor)
			else ("byte 0x%02X at byte %d is not valid UTF-8"):format(string.byte(text, cursor), cursor)
		error("unsupported_text_metrics: " .. detail, 0)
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
		local shaped = matchers[1]
		while cursor <= #text do
			local byte = string.byte(text, cursor)
			if byte == SEAM_BYTE then
				previous, script, capitals = nil, nil, 0
				shaped = matchers[string.byte(text, cursor + 1)]
				cursor += 2
				continue
			end
			count += 1
			if byte == NEWLINE then
				indices[count] = 0
				previous, script, capitals = nil, nil, 0
				cursor += 1
				continue
			end
			local index = shaped.matching(text, cursor, script) or refuse(text, cursor)
			local facts = described[index]
			local own = facts.script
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
			capitals = if facts.capital then capitals + 1 else 0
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
	return { tokens = tokens, described = described, spaces = spaces, ideographs = ideographs, runOf = runOf }
end

return { create = create, seam = seam, SEAM = SEAM }
