--!strict

return function(source: string, replacement: (string) -> string): string
	local pieces: { string }, last, cursor, len = {}, 1, 1, #source
	while cursor <= len do
		local byte = source:byte(cursor)
		local comment = byte == 45 and source:byte(cursor + 1) == 45
		local start = if comment then 3 else 1
		local equals = source:match("^%[(=*)%[", cursor + start - 1)
		local finish: number? = nil
		if equals then
			local _, lastPos = source:find("]" .. equals .. "]", cursor + start + #equals + 1, true)
			finish = assert(lastPos, "unterminated long source literal")
		elseif comment then
			finish = (source:find("\n", cursor, true) or (len + 1)) - 1
		elseif byte == 34 or byte == 39 or byte == 96 then
			local i = cursor + 1
			while i <= len do
				local b = source:byte(i)
				if b == 92 then
					i += 2
				elseif b == byte then
					finish = i
					break
				else
					i += 1
				end
			end
			assert(finish, "unterminated source string")
		end
		if finish then
			if last < cursor then
				pieces[#pieces + 1] = source:sub(last, cursor - 1)
			end
			pieces[#pieces + 1] = source:sub(cursor, finish)
			cursor = finish + 1
			last = cursor
		else
			local identifier = source:match("^[%a_][%w_]*", cursor)
			local prev = source:byte(cursor - 1)
			if identifier == "require" and prev ~= 46 and prev ~= 58 then
				local prefix = source:match("^%s*%(?%s*", cursor + 7) or ""
				local at = cursor + 7 + #prefix
				local quote = source:sub(at, at)
				assert(quote == '"' or quote == "'", "place requires literal module imports")
				local ending = assert(source:find(quote, at + 1, true), "unterminated module import")
				local target = source:sub(at + 1, ending - 1)
				assert(not target:find("\\", 1, true), "escaped module paths are unsupported")
				local consumed = ending
				if prefix:find("(", 1, true) then
					consumed += #assert(source:match("^%s*%)", ending + 1), "literal require must have one argument")
				end
				if last < cursor then
					pieces[#pieces + 1] = source:sub(last, cursor - 1)
				end
				pieces[#pieces + 1] = replacement(target)
				cursor = consumed + 1
				last = cursor
			else
				cursor += if identifier then #identifier else 1
			end
		end
	end
	if last <= len then
		pieces[#pieces + 1] = source:sub(last)
	end
	return table.concat(pieces)
end
