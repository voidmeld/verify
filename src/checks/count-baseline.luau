--!strict

local fs = require "@std/fs"
local json = require "@std/json"

export type Counts = { [string]: number }

local function validate(key: string, count: unknown): number
	assert(type(key) == "string" and key:match "%S", "expected a nonempty count key")
	assert(type(count) == "number" and count > 0 and count % 1 == 0, key .. ": expected a positive integer count")
	return count
end

local function decode(source: string): Counts
	local object = assert(json.asObject(json.deserialize(source)), "expected a count baseline object")
	local counts: Counts = {}
	for key, value in object do
		if type(key) == "string" then
			counts[key] = validate(key, value)
		end
	end
	return counts
end

local function read(path: string): Counts
	return if fs.exists(path) then decode(fs.readFileToString(path)) else {}
end

local function compare(counts: Counts, limits: Counts): ({ string }, { string }, number)
	local failures, reduced = {}, {}
	local total = 0
	for key, limit in limits do
		if (counts[key] or 0) < validate(key, limit) then
			table.insert(reduced, key)
		end
	end
	for key, count in counts do
		total += validate(key, count)
		local limit = limits[key] or 0
		if count > limit then
			table.insert(failures, `{key} exceeds {limit} with {count}`)
		end
	end
	table.sort(failures)
	table.sort(reduced)
	return failures, reduced, total
end

local function check(counts: Counts, limits: Counts, report: (string) -> ()): number
	local failures, _, total = compare(counts, limits)
	for _, message in failures do
		report(message)
	end
	report(`total: {total}`)
	return if #failures == 0 then 0 else 1
end

local function write(path: string, counts: Counts)
	if fs.exists(path) then
		local failures = compare(counts, read(path))
		assert(#failures == 0, path .. ": refusing to raise baseline\n" .. table.concat(failures, "\n"))
	end
	local keys: { string } = {}
	for key, count in counts do
		validate(key, count)
		table.insert(keys, key)
	end
	table.sort(keys)
	local lines: { string } = {}
	for _, key in keys do
		table.insert(lines, "\t" .. json.serialize(key) .. ": " .. json.serialize(counts[key]))
	end
	fs.writeStringToFile(path, "{\n" .. table.concat(lines, ",\n") .. "\n}\n")
end

return table.freeze { compare = compare, check = check, decode = decode, read = read, write = write }
