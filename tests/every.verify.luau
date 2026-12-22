--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Every = require "../src/roblox/every"

describe("running every item", function()
	it("runs the items after one that raises, and then raises all failures", function()
		local seen: { number } = {}
		local ok, failure = pcall(function(): nil
			Every.run({ 1, 2, 3 }, function(item: number)
				table.insert(seen, item)
				if item < 3 then
					error("item " .. item, 0)
				end
			end)
			return nil
		end)
		expect(seen):toEqual { 1, 2, 3 }
		expect(ok):toBe(false)
		expect(failure):toBe "item 1\nitem 2"
	end)
end)

return nil
