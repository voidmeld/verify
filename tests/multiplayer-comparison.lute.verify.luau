--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local run = require "./multiplayer-random-tree"

local SEEDS = 24
local FRAMES = 40

describe("random changes in a multiplayer place", function()
	it("leave every client with the tree of the server, also one that joins or rejoins half way", function(own)
		local compared, changes = 0, 0
		for seed = 1, SEEDS do
			local outcome = run(own, seed, FRAMES)
			expect(outcome.differences):toEqual {}
			compared += outcome.compared
			changes += outcome.changes
		end
		expect(compared):toBeGreaterThan(SEEDS * 100)
		expect(changes):toBeGreaterThan(SEEDS * 100)
	end)
end)

return nil
