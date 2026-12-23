--!strict
local function opaque(v: unknown)
	assert(type(v) ~= "function" and type(v) ~= "table", "expected an opaque VM value")
	return v
end
export type Value = typeof(opaque(nil)) | { [unknown]: Value } | ((...unknown) -> ...Value)
local held: unknown
local slot: { Value } = setmetatable({}, {
	__index = function(): unknown
		return held
	end,
})
local function value(item: unknown): Value
	held = item
	local res = slot[1]
	held = nil
	return res
end
local function invoke(v: Value, ...: unknown): ...Value
	assert(type(v) == "function", "expected a VM function")
	return v(...)
end
local function read(v: Value, k: unknown): Value
	assert(type(v) == "table", "expected a VM table")
	return v[k]
end
local function write(v: Value, k: unknown, item: Value)
	assert(type(v) == "table", "expected a VM table")
	v[k] = item
end
return { invoke = invoke, read = read, value = value, write = write }
