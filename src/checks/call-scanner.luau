--!strict

export type Call = { start: number, stop: number, args: { string } }

local ESCAPES: { [string]: string } = { n = "\n", t = "\t", r = "\r", a = "\a", b = "\b", f = "\f", v = "\v" }

local function skipQuoted(source: string, index: number): number
	local quote, cursor, len = string.byte(source, index), index + 1, #source
	while cursor <= len do
		local b = string.byte(source, cursor)
		if b == 92 then
			cursor += 2
		elseif b == quote then
			return cursor + 1
		else
			cursor += 1
		end
	end
	return len + 1
end

local function skipLong(source: string, index: number): number?
	local eq = string.match(source, "^%[(=*)%[", index)
	if eq == nil then
		return nil
	end
	local close = "]" .. eq .. "]"
	local found = string.find(source, close, index + #eq + 2, true)
	return if found == nil then #source + 1 else found + #close
end

local function skipComment(source: string, index: number): number
	local long = skipLong(source, index + 2)
	if long ~= nil then
		return long
	end
	local nl = string.find(source, "\n", index, true)
	return if nl == nil then #source + 1 else nl
end

local function skipIgnored(source: string, cursor: number): (number?, boolean)
	local b = string.byte(source, cursor)
	if b == 34 or b == 39 or b == 96 then
		return skipQuoted(source, cursor), false
	elseif b == 91 then
		local long = skipLong(source, cursor)
		if long ~= nil then
			return long, false
		end
	elseif b == 45 and string.byte(source, cursor + 1) == 45 then
		return skipComment(source, cursor), true
	end
	return nil, false
end

local function literalBytes(body: string): number
	local count, cursor, len = 0, 1, #body
	while cursor <= len do
		if string.byte(body, cursor) ~= 92 then
			count, cursor = count + 1, cursor + 1
			continue
		end
		local nxt = string.sub(body, cursor + 1, cursor + 1)
		local digits = string.match(body, "^%d%d?%d?", cursor + 1)
		local uni = string.match(body, "^u{(%x+)}", cursor + 1)
		if digits ~= nil then
			count, cursor = count + 1, cursor + 1 + #digits
		elseif uni ~= nil then
			count, cursor = count + #utf8.char(tonumber(uni, 16) or 0), cursor + 4 + #uni
		elseif nxt == "x" then
			count, cursor = count + 1, cursor + 4
		elseif nxt == "z" then
			cursor += 2
		else
			count, cursor = count + (if ESCAPES[nxt] ~= nil or nxt ~= "" then 1 else 0), cursor + 2
		end
	end
	return count
end

local function splitTop(text: string): { string }
	local parts: { string } = {}
	local depth, from, cursor, len = 0, 1, 1, #text
	while cursor <= len do
		local b = string.byte(text, cursor)
		if b == 34 or b == 39 or b == 96 then
			cursor = skipQuoted(text, cursor)
			continue
		elseif b == 40 or b == 91 or b == 123 then
			depth += 1
		elseif b == 41 or b == 93 or b == 125 then
			depth -= 1
		elseif b == 44 and depth == 0 then
			parts[#parts + 1], from = string.sub(text, from, cursor - 1), cursor + 1
		end
		cursor += 1
	end
	parts[#parts + 1] = string.sub(text, from)
	return parts
end

local function topLevel(expr: string): string
	local out: { string } = {}
	local depth, cursor, len = 0, 1, #expr
	while cursor <= len do
		local c = string.sub(expr, cursor, cursor)
		if c == '"' or c == "'" or c == "`" then
			cursor = skipQuoted(expr, cursor)
			if depth == 0 then
				out[#out + 1] = "S"
			end
			continue
		elseif c == "(" or c == "[" or c == "{" then
			if depth == 0 then
				out[#out + 1] = c
			end
			depth += 1
		elseif c == ")" or c == "]" or c == "}" then
			depth -= 1
			if depth == 0 then
				out[#out + 1] = c
			end
		elseif depth == 0 then
			out[#out + 1] = c
		end
		cursor += 1
	end
	return table.concat(out)
end

local function wholeCall(expr: string, prefix: string): { string }?
	if string.sub(expr, 1, #prefix) ~= prefix then
		return nil
	end
	local depth, cursor, len = 0, #prefix, #expr
	while cursor <= len do
		local b = string.byte(expr, cursor)
		if b == 34 or b == 39 or b == 96 then
			cursor = skipQuoted(expr, cursor)
			continue
		elseif b == 40 then
			depth += 1
		elseif b == 41 then
			depth -= 1
			if depth == 0 then
				return if cursor == len then splitTop(string.sub(expr, #prefix + 1, cursor - 1)) else nil
			end
		end
		cursor += 1
	end
	return nil
end

local function functionDefinitions(source: string): { [number]: boolean }
	local positions: { [number]: boolean } = {}
	local header, named, cursor, len = false, false, 1, #source
	while cursor <= len do
		local jumped, isComment = skipIgnored(source, cursor)
		if jumped ~= nil then
			header = if isComment then header else false
			cursor = jumped
		else
			local char = string.sub(source, cursor, cursor)
			if string.match(char, "[%a_]") ~= nil then
				local token = string.match(source, "^[%a_][%w_]*", cursor) or ""
				if token == "function" then
					header, named = true, false
				elseif header and not named then
					named = true
				else
					header = false
				end
				cursor += #token
			else
				if header and named and (char == "." or char == ":") then
					positions[cursor], named = true, false
				elseif string.match(char, "%s") == nil then
					header = false
				end
				cursor += 1
			end
		end
	end
	return positions
end

local function scanMatches(
	source: string,
	token: string,
	pattern: string,
	onMatch: (number, string, { [number]: boolean }) -> number
)
	if string.find(source, token, 1, true) == nil then
		return
	end
	local defs, cursor, len = functionDefinitions(source), 1, #source
	while cursor <= len do
		local jumped = skipIgnored(source, cursor)
		if jumped ~= nil then
			cursor = jumped
			continue
		end
		local hit = string.match(source, pattern, cursor)
		cursor = if hit ~= nil then onMatch(cursor, hit, defs) else cursor + 1
	end
end

local function findCalls(source: string, needle: string): { Call }
	local calls: { Call } = {}
	local name, len = string.sub(needle, 2, -2), #source
	scanMatches(
		source,
		name,
		"^" .. string.sub(needle, 1, 1) .. "%s*" .. name .. "%s*%(",
		function(cursor, opening, defs)
			if defs[cursor] then
				return cursor + #opening
			end
			local depth, scan = 1, cursor + #opening
			while scan <= len and depth > 0 do
				local b = string.byte(source, scan)
				if b == 34 or b == 39 or b == 96 then
					scan = skipQuoted(source, scan)
					continue
				elseif b == 40 or b == 91 or b == 123 then
					depth += 1
				elseif b == 41 or b == 93 or b == 125 then
					depth -= 1
				end
				scan += 1
			end
			calls[#calls + 1] =
				{ start = cursor, stop = scan - 1, args = splitTop(string.sub(source, cursor + #opening, scan - 2)) }
			return scan
		end
	)
	return calls
end

local function findReferences(source: string, member: string): { number }
	local positions: { number } = {}
	scanMatches(source, member, "^%.%s*" .. member .. "%f[^%w_]", function(cursor, ref, defs)
		local compact = string.gsub(string.sub(source, math.max(1, cursor - 80), cursor - 1), "%s", "")
		local decl = defs[cursor] == true and string.match(source, "^%s*%(", cursor + #ref) ~= nil
		if
			not decl
			and string.match(compact, "type%([%w_%.:]*$") == nil
			and string.match(compact, "typeof%([%w_%.:]*$") == nil
		then
			positions[#positions + 1] = cursor
		end
		return cursor + #ref
	end)
	return positions
end

local function lineOf(source: string, position: number): number
	local line, cursor = 1, 1
	while true do
		local found = string.find(source, "\n", cursor, true)
		if found == nil or found >= position then
			return line
		end
		line += 1
		cursor = found + 1
	end
end

return {
	skipQuoted = skipQuoted,
	skipLong = skipLong,
	skipComment = skipComment,
	literalBytes = literalBytes,
	splitTop = splitTop,
	topLevel = topLevel,
	wholeCall = wholeCall,
	functionDefinitions = functionDefinitions,
	findCalls = findCalls,
	lineOf = lineOf,
	findReferences = findReferences,
}
