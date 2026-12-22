--!strict

local fs = require "@std/fs"

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Rows = require "../examples/multiplayer-place/rows"
local simulate = require "../examples/multiplayer-place/simulator"

local RECORDED = "tests/fixtures/multiplayer-place-studio.tsv"

describe("the shared multiplayer place example", function()
	it("reports the rows that Studio reported for the same files", function()
		local report = simulate()
		expect({ report.total, report.passed }):toEqual { 1, 1 }
		expect(report.executor):toBe "simulated-multiplayer"
		local simulated = Rows.parse(assert(report.results[1].artifacts[1].content))
		local same, different, measured = Rows.compare(simulated, Rows.parse(fs.readFileToString(RECORDED)))
		expect(different):toEqual {}
		expect(measured):toEqual {}
		expect(#same):toBe(#simulated.order)
	end)

	it("lists rows that differ, are missing or are only measured in Studio", function()
		local same, different, measured =
			Rows.compare(Rows.parse "a\t1\nb\t2\nc\t3", Rows.parse "a\t1\nb\t9\nextra\tseen")
		expect(same):toEqual { "a" }
		expect(different):toEqual { "b: simulated 2, Studio 9", "c: simulated 3, Studio did not report it" }
		expect(measured):toEqual { "extra: Studio seen" }
	end)
end)

return nil
