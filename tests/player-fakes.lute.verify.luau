--!strict

local Test = require "./harness"
local Lute = require "../src/lute"
local Environment = require "../src/roblox/environment-types"

local function fixture(own: (() -> ()) -> (), configured: boolean?)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	if configured then
		engine.environment.fake("Players.GetPlayerByUserId", function(): string
			return "configured"
		end)
	end
	local players = engine.service "Players"
	local first = engine.newInstance("Player", true)
	first.Name, first.UserId, first.Parent = "First", 11, players
	local second = engine.newInstance("Player", true)
	second.Name, second.UserId, second.Parent = "Second", 22, players
	return engine, players, first, second
end

local function call(environment: Environment.Environment, object: unknown, name: string, ...: unknown): unknown
	local service = environment.assertInstance(object)
	return (environment.method(service, name)(service, ...))
end

local function list(environment: Environment.Environment, object: unknown): { unknown }
	local value = call(environment, object, "GetPlayers")
	assert(type(value) == "table")
	local out: { unknown } = {}
	for _, entry in value do
		out[#out + 1] = entry
	end
	return out
end

Test.describe("base Players simulation", function()
	Test.it("lists the Player children", function(own)
		local engine, players, first, second = fixture(own)
		local listed = list(engine.environment, players)
		Test.expect(#listed):toEqual(2)
		Test.expect(listed[1]):toBe(first)
		Test.expect(listed[2]):toBe(second)
	end)

	Test.it("finds a Player by user id and returns nil for an unknown id", function(own)
		local engine, players, _, second = fixture(own)
		Test.expect(call(engine.environment, players, "GetPlayerByUserId", 22)):toBe(second)
		Test.expect(call(engine.environment, players, "GetPlayerByUserId", 99)):toBeNil()
	end)

	Test.it("maps a character back to its Player", function(own)
		local engine, players, first, second = fixture(own)
		local character = engine.newInstance "Model"
		first.Character = character
		Test.expect(call(engine.environment, players, "GetPlayerFromCharacter", character)):toBe(first)
		Test.expect(call(engine.environment, players, "GetPlayerFromCharacter", engine.newInstance "Model")):toBeNil()
		Test.expect(second.Character):toBeNil()
	end)

	Test.it("lets a configured fake win", function(own)
		local engine, players = fixture(own, true)
		Test.expect(call(engine.environment, players, "GetPlayerByUserId", 11)):toEqual "configured"
	end)
end)

return nil
