--!strict

local function extends(c: number): boolean
	return (c >= 0x0300 and c <= 0x036F)
		or (c >= 0x1AB0 and c <= 0x1AFF)
		or (c >= 0x1DC0 and c <= 0x1DFF)
		or (c >= 0x20D0 and c <= 0x20FF)
		or (c >= 0xFE00 and c <= 0xFE0F)
		or (c >= 0xFE20 and c <= 0xFE2F)
		or (c >= 0x1F3FB and c <= 0x1F3FF)
		or (c >= 0xE0020 and c <= 0xE007F)
		or c == 0x200C
end

local function graphemes(text: string): () -> (number?, number?)
	assert(type(text) == "string", "utf8.graphemes expects a string")
	local length = #text
	local iterator, state, control = utf8.codes(text)
	local cursor: number, pendingStart: number?, pendingStop, joined, exhausted = control, nil, 0, false, false
	return function(): (number?, number?)
		while not exhausted do
			local pos, cp = iterator(state, cursor)
			if pos == nil then
				exhausted = true
				break
			end
			cursor = pos
			local stop = pos + #utf8.char(cp) - 1
			if pendingStart == nil then
				pendingStart, pendingStop, joined = pos, stop, cp == 0x200D
			elseif joined or extends(cp) or cp == 0x200D then
				pendingStop, joined = stop, cp == 0x200D
			else
				local first, last = pendingStart, pendingStop
				pendingStart, pendingStop, joined = pos, stop, false
				return first, last
			end
		end
		if pendingStart ~= nil and pendingStop <= length then
			local first, last = pendingStart, pendingStop
			pendingStart = nil
			return first, last
		end
		return nil, nil
	end
end

local function create(): { [string]: unknown }
	local native: { [string]: unknown } = {
		char = utf8.char,
		charpattern = utf8.charpattern,
		codepoint = utf8.codepoint,
		codes = utf8.codes,
		len = utf8.len,
		offset = utf8.offset,
		graphemes = graphemes,
	}
	return table.freeze(native)
end

return table.freeze { create = create, graphemes = graphemes }
