--!strict

local Test = require "./harness"
local Lute = require "../src/lute"

local function fixture(own: (() -> ()) -> (), fakes: { [string]: unknown }?)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	if fakes then
		for member, handler in fakes do
			engine.environment.fake(member, handler)
		end
	end
	local players = engine.service "Players"
	local first = engine.newInstance("Player", true)
	first.Name, first.UserId, first.Parent = "First", 11, players
	local second = engine.newInstance("Player", true)
	second.Name, second.UserId, second.Parent = "Second", 22, players
	return engine, players, first, second
end

Test.describe("base Players simulation", function()
	Test.it("lists the Player children", function(own)
		local _, players, first, second = fixture(own)
		local listed = players:GetPlayers()
		Test.expect(#listed):toEqual(2)
		Test.expect(listed[1]):toBe(first)
		Test.expect(listed[2]):toBe(second)
	end)

	Test.it("finds a Player by user id and returns nil for an unknown id", function(own)
		local _, players, _, second = fixture(own)
		Test.expect(players:GetPlayerByUserId(22)):toBe(second)
		Test.expect(players:GetPlayerByUserId(99)):toBeNil()
	end)

	Test.it("maps a character back to its Player", function(own)
		local engine, players, first, second = fixture(own)
		local character = engine.newInstance "Model"
		first.Character = character
		Test.expect(players:GetPlayerFromCharacter(character)):toBe(first)
		Test.expect(players:GetPlayerFromCharacter(engine.newInstance "Model")):toBeNil()
		Test.expect(second.Character):toBeNil()
	end)

	Test.it("lets a configured fake win", function(own)
		local _, players = fixture(own, {
			["Players.GetPlayerByUserId"] = function(): string
				return "configured"
			end,
		})
		Test.expect(players:GetPlayerByUserId(11)):toEqual "configured"
	end)
end)

return nil
