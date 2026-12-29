--!strict

local Schema = require "./schema"

export type Document = { read path: string, read text: string }

local function restate(line: string, status: string): string
	assert(string.find(status, "[\r\n]") == nil, "a row status must be one line")
	local body = string.match(line, "^(.-)%s*|%s*$")
	if body == nil then
		error("not a closed table row: " .. line, 0)
	end
	for at = #body, 1, -1 do
		if string.sub(body, at, at) == "|" and string.sub(body, at - 1, at - 1) ~= "\\" then
			return ("%s %s |"):format(string.sub(body, 1, at), (string.gsub(status, "|", "\\|")))
		end
	end
	error("not a table row: " .. line, 0)
end

local function diff(document: Document, edits: { [number]: string }, context: number?): string
	local around = Schema.number(context or 3, "diff context", 0, true)
	local lines = string.split(document.text, "\n")
	local terminated = lines[#lines] == ""
	if terminated then
		table.remove(lines)
	end
	local changed: { number } = {}
	for number in edits do
		assert(lines[number] ~= nil, ("%s has no line %d"):format(document.path, number))
		changed[#changed + 1] = number
	end
	if #changed == 0 then
		return ""
	end
	table.sort(changed)
	local out = { "--- a/" .. document.path, "+++ b/" .. document.path }
	local function emit(sign: string, text: string, number: number)
		out[#out + 1] = sign .. text
		if number == #lines and not terminated then
			out[#out + 1] = "\\ No newline at end of file"
		end
	end
	local index = 1
	while index <= #changed do
		local first, last = math.max(1, changed[index] - around), math.min(#lines, changed[index] + around)
		while changed[index + 1] ~= nil and changed[index + 1] - around <= last + 1 do
			index += 1
			last = math.min(#lines, changed[index] + around)
		end
		index += 1
		out[#out + 1] = ("@@ -%d,%d +%d,%d @@"):format(first, last - first + 1, first, last - first + 1)
		local number = first
		while number <= last do
			local stop = number
			while edits[stop] ~= nil do
				stop += 1
			end
			if stop == number then
				emit(" ", lines[number], number)
				number += 1
				continue
			end
			for at = number, stop - 1 do
				emit("-", lines[at], at)
			end
			for at = number, stop - 1 do
				emit("+", edits[at], at)
			end
			number = stop
		end
	end
	return table.concat(out, "\n") .. "\n"
end

return { restate = restate, diff = diff }
