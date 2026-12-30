--!strict
local function ensure(condition: unknown, message: string, level: number?)
	if not condition then
		error(message, (level or 2) + 1)
	end
end
local function fingerprint(text: string): string
	local hash = 2166136261
	for i = 1, #text do
		hash = bit32.band(bit32.bxor(hash, string.byte(text, i)) * 16777619, 0xFFFFFFFF)
	end
	return ("%08x-%d"):format(hash, #text)
end
local function micros(seconds: number): number
	return math.max(0, math.floor(seconds * 1e6 + 0.5))
end
local function sortedKeys<T>(map: { read [string]: T }): { string }
	local keys: { string } = {}
	for key in map do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end
local function setOf<T>(list: { T }?): { [T]: boolean }
	local set: { [T]: boolean } = {}
	for _, item in list or {} do
		set[item] = true
	end
	return set
end
local function extend<T>(into: { T }, items: { T }?): { T }
	for _, item in items or {} do
		into[#into + 1] = item
	end
	return into
end
local function merge<V>(into: { [string]: V }, extra: { [string]: V }?): { [string]: V }
	for key, value in extra or {} do
		into[key] = value
	end
	return into
end
local function list(v: unknown): { unknown }
	local out: { unknown } = {}
	for _, item in if type(v) == "table" then v else {} do
		out[#out + 1] = item
	end
	return out
end
local function fieldOf(v: unknown, key: unknown): unknown
	for name, item in if type(v) == "table" then v else {} do
		if name == key then
			return item
		end
	end
	return nil
end
local function startsWithAny(value: string, prefixes: { string }): boolean
	for _, prefix in prefixes do
		if string.sub(value, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end
local function finite(v: unknown): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end
local function finiteNonnegative(v: unknown): boolean
	return type(v) == "number" and finite(v) and v >= 0
end
local function nonnegativeInteger(v: unknown): boolean
	return type(v) == "number" and finiteNonnegative(v) and v % 1 == 0
end
local function positiveInteger(v: number?, fallback: number, label: string): number
	local n = if v == nil then fallback else v
	ensure(type(n) == "number" and n >= 1 and n % 1 == 0, label .. " must be a positive integer", 3)
	return n
end
local function positiveFinite(v: number?, label: string): number?
	ensure(v == nil or (type(v) == "number" and finite(v) and v > 0), label .. " must be a positive finite number", 3)
	return v
end
local function checkedNumber(v: unknown): number
	assert(type(v) == "number")
	return v
end
local function checkedString(v: unknown): string
	assert(type(v) == "string")
	return v
end
local function stringFields(v: unknown): { [string]: unknown }
	assert(type(v) == "table", "expected a record")
	local out: { [string]: unknown } = {}
	for k, item in v do
		if type(k) == "string" then
			out[k] = item
		end
	end
	return out
end
local function record(v: unknown, label: string): { [string]: unknown }
	assert(type(v) == "table", label .. " must be a table")
	assert(getmetatable(v) == nil, label .. " must be a plain table")
	return stringFields(v)
end
local function plainRecord(v: unknown): { [string]: unknown }?
	return if type(v) == "table" and getmetatable(v) == nil then stringFields(v) else nil
end
local function denseRows(v: unknown, count: number): boolean
	if type(v) ~= "table" or getmetatable(v) ~= nil or #v ~= count then
		return false
	end
	for k in v do
		if type(k) ~= "userdata" and (type(k) ~= "number" or k < 1 or k > count or k % 1 ~= 0) then
			return false
		end
	end
	return true
end
local function exactKeys(v: unknown, fields: { [string]: boolean }): boolean
	if type(v) ~= "table" or getmetatable(v) ~= nil then
		return false
	end
	local count = 0
	for k in v do
		if type(k) ~= "string" or fields[k] ~= true then
			return false
		end
		count += 1
	end
	for _ in fields do
		count -= 1
	end
	return count == 0
end
local function copyStrings(v: unknown, label: string): { string }
	ensure(type(v) == "table", label .. " must be an array", 3)
	assert(type(v) == "table")
	local out: { string } = {}
	for i, item in v do
		ensure(
			type(i) == "number" and i == #out + 1 and type(item) == "string",
			label .. " must be a dense string array",
			3
		)
		out[#out + 1] = checkedString(item)
	end
	return out
end
local function stringMap(v: unknown, label: string): { [string]: string }
	ensure(type(v) == "table", label .. " must be a string map", 3)
	assert(type(v) == "table")
	local out: { [string]: string } = {}
	for k, item in v do
		ensure(type(k) == "string" and type(item) == "string", label .. " must contain only string keys and values", 3)
		out[checkedString(k)] = checkedString(item)
	end
	return out
end
local function denseRecords<T>(v: unknown, label: string, kind: string, parse: ({ [string]: unknown }, number) -> T): { T }
	ensure(type(v) == "table", label .. " must be an array", 3)
	assert(type(v) == "table")
	local out: { T } = {}
	for i, item in v do
		ensure(
			type(i) == "number" and i == #out + 1 and type(item) == "table",
			label .. " must be a dense " .. kind .. " array",
			3
		)
		out[#out + 1] = parse(record(item, label), checkedNumber(i))
	end
	return out
end
local function denseNumbers(v: unknown, pred: (unknown) -> boolean, msg: string): { number }
	assert(type(v) == "table", "evidence requires a dense array")
	assert(denseRows(v, #v), "evidence requires a dense array")
	local out: { number } = {}
	for _, item in v do
		assert(pred(item), msg)
		out[#out + 1] = checkedNumber(item)
	end
	return out
end
local function nonemptyText(v: unknown, label: string): string
	assert(type(v) == "string" and v:find "%S" ~= nil, label .. " must be a nonempty string")
	return v
end
local function requiredString(v: unknown, label: string): string
	ensure(type(v) == "string" and v ~= "", label .. " must be a non-empty string", 3)
	return checkedString(v)
end
local function optionalString(v: unknown, label: string): string?
	return if v == nil then nil else requiredString(v, label)
end
local function enumValue<T>(v: unknown, valid: { [string]: T }, label: string, field: string, kind: string): T
	local text = requiredString(v, label .. "." .. field)
	local matched = valid[text]
	ensure(matched ~= nil, label .. " contains an unknown " .. kind .. ": " .. text, 3)
	return assert(matched)
end
local function nonnegativeNumber(v: unknown, label: string): number
	ensure(finiteNonnegative(v), label .. " must be a non-negative number", 3)
	return checkedNumber(v)
end
return {
	setOf = setOf,
	extend = extend,
	merge = merge,
	list = list,
	fieldOf = fieldOf,
	startsWithAny = startsWithAny,
	ensure = ensure,
	nonemptyText = nonemptyText,
	positiveInteger = positiveInteger,
	positiveFinite = positiveFinite,
	checkedNumber = checkedNumber,
	checkedString = checkedString,
	fingerprint = fingerprint,
	micros = micros,
	record = record,
	plainRecord = plainRecord,
	stringFields = stringFields,
	stringMap = stringMap,
	denseRecords = denseRecords,
	denseNumbers = denseNumbers,
	sortedKeys = sortedKeys,
	copyStrings = copyStrings,
	requiredString = requiredString,
	optionalString = optionalString,
	enumValue = enumValue,
	nonnegativeNumber = nonnegativeNumber,
	finite = finite,
	finiteNonnegative = finiteNonnegative,
	nonnegativeInteger = nonnegativeInteger,
	denseRows = denseRows,
	exact = exactKeys,
}
