--!strict
local Access = require "../src/roblox/attribute-access"
local test = require "./harness"
local describe, it, expect = test.describe, test.it, test.expect
describe("attribute access", function()
	it("checks configured receivers, carried keys and bounded writes", function()
		local check = Access.configure {
			stringLimit = 4,
			boundedCalls = { "bounded(" },
			protectedReceivers = { "actor" },
			protectedNames = { Label = true },
			excludedPaths = {},
		}
		expect(check.lintFile("example", 'actor:SetAttribute("X", true)')[1].rule):toBe "raw-player-attribute-write"
		expect(check.lintFile("example", 'node:GetAttribute("Label")')[1].rule):toBe "raw-carried-read"
		expect(#check.lintFile("example", 'node:SetAttribute("X", bounded(value))')):toBe(0)
		expect(#check.lintFile("example", 'node:SetAttribute("X", "12345")')):toBe(1)
	end)
end)
return nil
