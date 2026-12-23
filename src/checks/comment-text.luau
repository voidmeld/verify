--!strict

local function lineEnd(source: string, index: number): number
	local ending = string.find(source, "\n", index, true)
	return if ending == nil then #source + 1 else ending
end

local function hashComments(source: string): { number }
	local found: { number } = {}
	local index, len = 1, #source
	while index <= len do
		local b = string.byte(source, index)
		if b == 39 or b == 34 then
			index += 1
			while index <= len do
				local c = string.byte(source, index)
				if c == 92 then
					index += 2
				elseif c == b then
					index += 1
					break
				elseif c == 10 then
					break
				else
					index += 1
				end
			end
		elseif b == 35 then
			if index ~= 1 or string.byte(source, 2) ~= 33 then
				found[#found + 1] = index
			end
			index = lineEnd(source, index)
		else
			index += 1
		end
	end
	return found
end

local function withoutHashComments(source: string, starts: { number }): string
	local pieces: { string } = {}
	local cursor = 1
	for _, start in starts do
		local lineStart = start
		while lineStart > 1 and string.byte(source, lineStart - 1) ~= 10 do
			lineStart -= 1
		end
		local prefix = string.sub(source, lineStart, start - 1)
		local finish = lineEnd(source, start)
		if string.match(prefix, "^[ \t]*$") ~= nil then
			pieces[#pieces + 1] = string.sub(source, cursor, lineStart - 1)
			cursor = math.min(finish + 1, #source + 1)
		else
			pieces[#pieces + 1] = string.sub(source, cursor, lineStart - 1) .. (string.gsub(prefix, "%s+$", ""))
			cursor = finish
		end
	end
	pieces[#pieces + 1] = string.sub(source, cursor)
	return table.concat(pieces)
end

return { hashComments = hashComments, withoutHashComments = withoutHashComments }
