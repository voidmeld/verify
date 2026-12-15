--!strict

local Test = require "../harness"

local runs = 0
Test.it("green", function()
	runs += 1
	Test.expect(runs):toBe(1)
end)
Test.it("red", function()
	Test.expect(1):toBe(2)
end)
return nil
