--!strict

local Players = require "../src/simulated-players"
local Test = require "./harness"

local describe, it, expect = Test.describe, Test.it, Test.expect

local function tally(players: number): Players.Authority
	local total = 0
	local served = 0
	local own: { [number]: number } = {}
	return {
		name = "tally",
		players = players,
		prepare = function()
			for player = 1, players do
				own[player] = 0
			end
		end,
		act = function(player: number, input: Players.Record): unknown
			local amount = input.amount
			assert(type(amount) == "number" and amount > 0, "a positive amount is required")
			total += amount
			own[player] += amount
			return total
		end,
		serve = function(input: Players.Record): unknown
			assert(input.kind == "tick")
			served += 1
			return served
		end,
		project = function(player: number): Players.Record
			return { total = total, mine = own[player], nested = { mine = own[player] } }
		end,
		facts = function(): Players.Record
			return { total = total, served = served }
		end,
		now = function(): number
			return served
		end,
	}
end

describe("simulated players", function()
	it("routes each simulated client through the server authority and replicates every view", function()
		local run = Players.run {
			{
				id = "tally-three",
				name = "three simulated clients share one server tally",
				world = function()
					return tally(3)
				end,
				run = function(session: Players.Session)
					session.context:expect(session.players):toBe(3)
					session.context:expect(session.act(2, { amount = 5 })):toBe(5)
					session.context:expect(session.act(3, { amount = 2 })):toBe(7)
					local first = session.view(1)
					session.context:expect(first.total):toBe(7)
					session.context:expect(first.mine):toBe(0)
					session.context:expect(session.view(2).mine):toBe(5)
					session.context:expect(session.act(1, { amount = 1 })):toBe(8)
					session.context:expect(first.total):toBe(7)
					local nested = Players.field(session.view(1), "nested")
					session.context:expect(Players.field(nested, "mine")):toBe(1)
					session.context:expect(session.serve { kind = "tick" }):toBe(1)
					local facts = session.facts()
					session.context:expect(facts.total):toBe(8)
					session.context:expect(facts.replications):toBe(5)
					session.note("total", 8)
				end,
			},
			{
				id = "tally-stranger",
				name = "a client outside the world is refused",
				world = function()
					return tally(2)
				end,
				run = function(session: Players.Session)
					session.act(3, { amount = 1 })
				end,
			},
		}
		local results: { [string]: string } = {}
		for _, result in run.report.results do
			results[result.id] = result.status
		end
		assert(results["tally-three"] == "passed", table.concat(Players.failures(run), "\n"))
		expect(results["tally-stranger"]):toBe "failed"
		expect(run.report.executor):toBe "simulated-multiplayer"
		expect(run.notes["tally-three"].total):toBe(8)
		expect(#Players.failures(run)):toBe(1)
	end)

	it("replicates accepted respawns and fences disconnected clients until rejoin", function()
		local function world(): Players.Authority
			local authority = tally(2)
			local present = true
			local project = authority.project
			authority.project = function(player)
				assert(player ~= 1 or present, "projected a disconnected client")
				return project(player)
			end
			authority.lifecycle = function(player, transition)
				if player ~= 1 then
					return false
				end
				present = transition ~= "disconnect"
				if transition == "respawn" then
					authority.act(player, { amount = 1 })
				end
				return true
			end
			return authority
		end
		local scenarios: { Players.Scenario } = {
			{
				id = "return",
				name = "a returning client receives the current view",
				world = world,
				run = function(session)
					assert(not session.lifecycle(1, "rejoin"))
					assert(not session.lifecycle(2, "disconnect"))
					assert(session.lifecycle(1, "respawn"))
					assert(session.view(2).total == 1)
					assert(session.lifecycle(1, "disconnect"))
					assert(not session.lifecycle(1, "respawn"))
					assert(not session.lifecycle(1, "disconnect"))
					session.act(2, { amount = 5 })
					assert(session.lifecycle(1, "rejoin"))
					assert(session.view(1).total == 6)
					assert(session.act(1, { amount = 2 }) == 8)
				end,
			},
		}
		for _, action in { "act", "view" } do
			table.insert(scenarios, {
				id = action,
				name = "a disconnected client cannot " .. action,
				world = world,
				run = function(session: Players.Session)
					assert(session.lifecycle(1, "disconnect"))
					if action == "act" then
						session.act(1, { amount = 1 })
					else
						session.view(1)
					end
				end,
			})
		end
		local failures = Players.failures(Players.run(scenarios))
		assert(#failures == 2, table.concat(failures, "\n"))
		for _, message in failures do
			assert(string.find(message, "disconnected client client-1", 1, true), message)
		end
	end)

	it("names clients by seat and refuses seats outside the world", function()
		expect(Players.actor(4)):toBe "client-4"
		expect(Players.playerOf("client-4", 4)):toBe(4)
		expect(Players.playerOf("client-5", 4)):toBeNil()
		expect(Players.playerOf("server", 4)):toBeNil()
		expect(Players.playerOf("client-0", 4)):toBeNil()
	end)
end)

return nil
