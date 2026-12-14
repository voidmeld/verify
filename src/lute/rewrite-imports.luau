--!strict

local function rewrite(source: string, replacement: (string) -> string): string
	local pieces: { string } = {}
	local cursor = 1
	while cursor <= #source do
		local byte = source:byte(cursor)
		local comment = byte == 45 and source:byte(cursor + 1) == 45
		local start = if comment then 3 else 1
		local equals = source:match("^%[(=*)%[", cursor + start - 1)
		local finish: number? = nil
		if equals then
			local _, last = source:find("]" .. equals .. "]", cursor + start + #equals + 1, true)
			assert(last, "unterminated long source literal")
			finish = last
		elseif comment then
			finish = (source:find("\n", cursor, true) or (#source + 1)) - 1
		elseif byte == 34 or byte == 39 or byte == 96 then
			local quote = source:sub(cursor, cursor)
			local index = cursor + 1
			while index <= #source do
				if source:sub(index, index) == "\\" then
					index += 2
				elseif source:sub(index, index) == quote then
					finish = index
					break
				else
					index += 1
				end
			end
			assert(finish, "unterminated source string")
		end
		if finish then
			table.insert(pieces, source:sub(cursor, finish))
			cursor = finish + 1
		else
			local identifier = source:match("^[%a_][%w_]*", cursor)
			if
				identifier == "require"
				and source:sub(cursor - 1, cursor - 1) ~= "."
				and source:sub(cursor - 1, cursor - 1) ~= ":"
			then
				local prefix = source:match("^%s*%(?%s*", cursor + 7) or ""
				local at = cursor + 7 + #prefix
				local quote = source:sub(at, at)
				assert(quote == '"' or quote == "'", "place requires literal module imports")
				local ending = source:find(quote, at + 1, true)
				assert(ending, "unterminated module import")
				local target = source:sub(at + 1, ending - 1)
				assert(not target:find("\\", 1, true), "escaped module paths are unsupported")
				local consumed = ending
				if prefix:find("(", 1, true) then
					local suffix = source:match("^%s*%)", ending + 1)
					assert(suffix, "literal require must have one argument")
					consumed += #suffix
				end
				table.insert(pieces, replacement(target))
				cursor = consumed + 1
			elseif identifier then
				table.insert(pieces, identifier)
				cursor += #identifier
			else
				table.insert(pieces, source:sub(cursor, cursor))
				cursor += 1
			end
		end
	end
	return table.concat(pieces)
end
return rewrite
