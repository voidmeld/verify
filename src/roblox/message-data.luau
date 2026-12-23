--!strict
local D = require "./datatypes"

local function copy(value: unknown, values: boolean, active: { [unknown]: boolean? }?): unknown
	local kind = D.typeof(value)
	if kind ~= type(value) then
		assert(values and D.isAttributeType(kind) and kind ~= "Instance", "unsupported payload value")
		return value
	elseif type(value) == "table" then
		local path = active or {}
		assert(not path[value], "payload must not contain cycles")
		path[value] = true
		local result: { [string | number]: unknown }, keyType: string?, count = {}, nil, 0
		for key, child in value do
			assert(type(key) == "string" or type(key) == "number", "payload keys must be strings or numbers")
			assert(keyType == nil or keyType == type(key), "payload must not mix array and dictionary keys")
			keyType, count = type(key), count + 1
			assert(type(key) ~= "number" or (key >= 1 and key % 1 == 0), "payload array keys must be positive integers")
			result[key] = copy(child, values, path)
		end
		assert(keyType ~= "number" or #result == count, "payload arrays must not have holes")
		path[value] = nil
		return result
	elseif type(value) == "number" then
		assert(value == value and math.abs(value) < math.huge, "payload numbers must be finite")
		return value
	elseif value == nil or type(value) == "boolean" or type(value) == "string" then
		return value
	end
	error("unsupported payload value", 2)
end

return { copy = copy }
