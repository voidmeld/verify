--!strict

local Test = require "../harness"

local function field(value: unknown, key: unknown): unknown
	assert(type(value) == "table")
	for name, item in value do
		if name == key then
			return item
		end
	end
	return nil
end

local function has(value: unknown, expected: { [string]: unknown })
	local actual: { [string]: unknown } = {}
	for name in expected do
		actual[name] = field(value, name)
	end
	Test.expect(actual):toEqual(expected)
end

return { field = field, has = has }
