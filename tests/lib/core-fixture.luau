--!strict

local Verify = require "../../src/core"

local function noop() end

local function clock()
	local value = 0
	return function(): number
		value += 0.001
		return value
	end
end

local function newHarness(source: string?, prefixIds: boolean?): Verify.Harness
	return Verify.createHarness { now = clock(), source = source, prefixIds = prefixIds }
end

local function run(harness: Verify.Harness, capabilities: { string }?): Verify.Report
	return harness:run { executor = "test", capabilities = capabilities or {}, environment = { revision = "fixture" } }
end

local function failMessage(fn: () -> ()): string
	local ok, thrown: unknown = pcall(fn)
	assert(not ok, "expected failure")
	return tostring(thrown)
end

return { noop = noop, clock = clock, newHarness = newHarness, run = run, failMessage = failMessage }
