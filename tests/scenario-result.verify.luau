--!strict
local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Verify = require "../src/core"
local Scenario = require "../src/core/scenario-result"

describe("single scenario result", function()
	it("binds the result to its case and requires observations from each named actor", function()
		local suite = Verify.createHarness {
			now = function()
				return 0
			end,
		}
		suite:case("arrival", function() end)
		local report = suite:run { executor = "test", capabilities = {}, environment = {} }
		local id = report.results[1].id
		local result, _, stage = Scenario.review(report, id, {}, nil)
		expect(result == report.results[1]):toEqual(true)
		expect(stage == nil):toEqual(true)
		local _, _, wrong = Scenario.review(report, "another", {}, nil)
		expect(wrong):toEqual "case"
		local _, _, missing = Scenario.review(report, id, { "client" }, nil)
		expect(missing):toEqual "actors"
	end)
end)
return nil
