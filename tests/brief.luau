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

return { array = array, asString = asString, constant = constant, failure = failure, find = find, throws = throws }
