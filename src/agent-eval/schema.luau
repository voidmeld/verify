--!strict

local Shape = require "../core/shape"

export type Record = { [string]: unknown }

local text, finite, sortedKeys = Shape.requiredString, Shape.finite, Shape.sortedKeys
local function absent(v: unknown): boolean
	return v == nil or type(v) == "userdata"
end
local function fail(label: string, message: string): never
	error(("%s %s"):format(label, message), 0)
end
local function expect(ok: boolean, label: string, message: string)
	if not ok then
		fail(label, message)
	end
end
local function field(v: unknown, key: string): unknown
	if type(v) == "table" then
		for name, item in v do
			if name == key then
				return if type(item) == "userdata" then nil else item
			end
		end
	end
	return nil
end
local function textOf(v: unknown): string?
	return if type(v) == "string" then v else nil
end
local function nonneg(v: unknown): number
	return if type(v) == "number" and finite(v) and v >= 0 then v else 0
end
local function finiteOf(v: unknown, divisor: number?): number?
	return if type(v) == "number" and finite(v) then (if divisor ~= nil then v / divisor else v) else nil
end
local function items(v: unknown): { unknown }
	local out: { unknown } = {}
	if type(v) == "table" then
		for _, item in v do
			table.insert(out, item)
		end
	end
	return out
end
local function record(v: unknown, label: string): Record
	if type(v) ~= "table" then
		return fail(label, "must be an object")
	end
	local fields: Record = {}
	for key, item in v do
		if type(key) ~= "string" then
			return fail(label, "must be an object with string keys")
		end
		fields[key] = item
	end
	return fields
end
local function optRecord(v: unknown, label: string): Record
	return if absent(v) then {} else record(v, label)
end
local function only(v: Record, label: string, fields: { string })
	local allowed: { [string]: boolean } = {}
	for _, name in fields do
		allowed[name] = true
	end
	for key in v do
		expect(allowed[key] == true, label, ("has an unknown field %q"):format(key))
	end
end
local function optionalText(v: unknown, label: string): string?
	return if absent(v) then nil else text(v, label)
end
local function identifier(v: unknown, label: string): string
	local s = text(v, label)
	expect(
		#s <= 64 and string.match(s, "^[A-Za-z0-9][A-Za-z0-9._-]*$") ~= nil,
		label,
		"must be an identifier of letters, digits, '.', '_' or '-' (at most 64 characters)"
	)
	return s
end
local function number(v: unknown, label: string, minimum: number?, integer: boolean?): number
	if type(v) ~= "number" or not finite(v) then
		return fail(label, "must be a finite number")
	end
	expect(minimum == nil or v >= minimum, label, ("must be at least %s"):format(tostring(minimum)))
	expect(integer ~= true or v % 1 == 0, label, "must be an integer")
	return v
end
local function optionalNumber(v: unknown, label: string, minimum: number?, integer: boolean?): number?
	return if absent(v) then nil else number(v, label, minimum, integer)
end
local function flag(v: unknown, label: string, default: boolean): boolean
	if absent(v) then
		return default
	end
	return if type(v) == "boolean" then v else fail(label, "must be a boolean")
end
local function list(v: unknown, label: string): { unknown }
	if absent(v) then
		return {}
	end
	if type(v) ~= "table" then
		return fail(label, "must be an array")
	end
	local out: { unknown }, count, maxKey = {}, 0, 0
	for key, item in v do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
			return fail(label, "must be an array")
		end
		out[key], count, maxKey = item, count + 1, math.max(maxKey, key)
	end
	expect(count == maxKey, label, "must be a dense array")
	return out
end
local function texts(v: unknown, label: string): { string }
	local out: { string } = {}
	for i, item in list(v, label) do
		out[i] = text(item, ("%s[%d]"):format(label, i))
	end
	return out
end
local function optionalTexts(v: unknown, label: string): { string }?
	return if absent(v) then nil else texts(v, label)
end
local function dictionary(v: unknown, label: string): { [string]: string }
	local out: { [string]: string } = {}
	if not absent(v) then
		for key, item in record(v, label) do
			out[key] = if type(item) == "string" then item else fail(("%s.%s"):format(label, key), "must be a string")
		end
	end
	return out
end
local function scores(v: unknown, label: string): { [string]: number }
	local out: { [string]: number } = {}
	if not absent(v) then
		for key, item in record(v, label) do
			out[key] = number(item, label .. "." .. key)
		end
	end
	return out
end
local function enum<T>(v: unknown, label: string, allowed: { [string]: T }, message: string): T
	local matched = allowed[text(v, label)]
	return if matched ~= nil then matched else fail(label, message)
end
local function uniqueKey<T>(seen: { [T]: boolean }, key: T, label: string, detail: string?)
	expect(not seen[key], label, detail or ("repeats %q"):format(tostring(key)))
	seen[key] = true
end
local function each<T>(v: unknown, label: string, allowed: { string }?, build: (Record, string, number) -> T): { T }
	local out: { T } = {}
	for i, item in list(v, label) do
		local w = ("%s[%d]"):format(label, i)
		local entry = record(item, w)
		if allowed ~= nil then
			only(entry, w, allowed)
		end
		out[i] = build(entry, w, i)
	end
	return out
end
local function canonical(v: unknown): string
	if type(v) == "string" then
		return string.format("%q", v)
	elseif type(v) == "number" or type(v) == "boolean" then
		return tostring(v)
	elseif type(v) ~= "table" then
		return "null"
	end
	local count, pieces: { string } = 0, {}
	for _ in v do
		count += 1
	end
	if count > 0 and #v == count then
		for _, item in v do
			table.insert(pieces, canonical(item))
		end
		return "[" .. table.concat(pieces, ",") .. "]"
	end
	for key, item in v do
		table.insert(pieces, canonical(tostring(key)) .. ":" .. canonical(item))
	end
	table.sort(pieces)
	return "{" .. table.concat(pieces, ",") .. "}"
end

return {
	absent = absent,
	fail = fail,
	expect = expect,
	field = field,
	textOf = textOf,
	nonneg = nonneg,
	finiteOf = finiteOf,
	items = items,
	record = record,
	optRecord = optRecord,
	only = only,
	text = text,
	optionalText = optionalText,
	identifier = identifier,
	finite = finite,
	number = number,
	optionalNumber = optionalNumber,
	flag = flag,
	list = list,
	texts = texts,
	optionalTexts = optionalTexts,
	dictionary = dictionary,
	scores = scores,
	enum = enum,
	uniqueKey = uniqueKey,
	each = each,
	sortedKeys = sortedKeys,
	canonical = canonical,
}
