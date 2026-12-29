--!strict

local Roblox = require "../src/roblox"
local Test = require "./harness"

local function constant<T>(value: T): (...unknown) -> T
	return function()
		return value
	end
end

local function throws<A...>(needle: string, body: (A...) -> ...unknown, ...: A...)
	local ok, message = pcall(body, ...)
	Test.expect(function()
		if not ok then
			error(message, 0)
		end
	end):toThrow(needle)
end

local function raised(needle: string, ok: boolean, message: unknown)
	assert(not ok, "expected the call to raise")
	Test.expect(tostring(message)):toContain(needle)
end

local function asNumber(value: unknown): number
	assert(type(value) == "number")
	return value
end

local function nothing(value: unknown): nil
	assert(value == nil, "expected no payload")
	return nil
end

local function rounded(values: { number }): { number }
	local result: { number } = {}
	for _, value in values do
		table.insert(result, math.floor(value * 1000 + 0.5) / 1000)
	end
	return result
end

local function asString(value: unknown): string
	assert(type(value) == "string")
	return value
end

local function array(value: unknown): { unknown }
	assert(type(value) == "table")
	local result: { unknown } = {}
	for _, item in value do
		table.insert(result, item)
	end
	return result
end

local function failure(body: () -> ()): string
	local ok, reason = pcall(function(): nil
		body()
		return nil
	end)
	Test.expect(ok):toBe(false)
	return tostring(reason)
end

local function find(root: Roblox.Instance, path: string): Roblox.Instance
	local current = root
	for name in string.gmatch(path, "[^%.]+") do
		current = assert(current:FindFirstChild(name), "missing " .. name .. " in " .. current:GetFullName())
	end
	return current
end

return {
	array = array,
	asNumber = asNumber,
	asString = asString,
	constant = constant,
	failure = failure,
	find = find,
	nothing = nothing,
	raised = raised,
	rounded = rounded,
	throws = throws,
}
