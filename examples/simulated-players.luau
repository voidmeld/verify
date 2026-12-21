--!strict

local process = require "@std/process"

local Core = require "../src/core"
local Players = require "../src/simulated-players"

local GOAL = 10

local function relay(players: number): Players.Authority
	local carried: { [number]: number } = {}
	local delivered = 0
	local ticks = 0
	return {
		name = "relay",
		players = players,
		prepare = function()
			for player = 1, players do
				carried[player] = 0
			end
		end,
		act = function(player: number, input: Players.Record): unknown
			local amount = input.amount
			assert(type(amount) == "number" and amount > 0, "a positive amount is required")
			if input.kind == "collect" then
				carried[player] += amount
			else
				assert(input.kind == "deliver" and carried[player] >= amount, "nothing to deliver")
				carried[player] -= amount
				delivered += amount
			end
			return delivered
		end,
		serve = function(input: Players.Record): unknown
			assert(input.kind == "tick", "the server only ticks")
			ticks += 1
			return ticks
		end,
		lifecycle = function(player: number, transition: Players.Transition): boolean
			if transition ~= "rejoin" then
				carried[player] = 0
			end
			return true
		end,
		project = function(player: number): Players.Record
			return { carried = carried[player], delivered = delivered, complete = delivered >= GOAL }
		end,
		facts = function(): Players.Record
			return { delivered = delivered, ticks = ticks }
		end,
		now = function(): number
			return ticks
		end,
	}
end

local run = Players.run {
	{
		id = "relay-goal",
		name = "three clients deliver to one shared goal",
		world = function()
			return relay(3)
		end,
		run = function(session: Players.Session)
			local expect = function(value: unknown)
				return session.context:expect(value)
			end
			for player = 1, session.players do
				session.act(player, { kind = "collect", amount = 4 })
			end
			expect(session.view(2).carried):toBe(4)
			session.act(1, { kind = "deliver", amount = 4 })
			session.act(2, { kind = "deliver", amount = 4 })
			expect(session.view(3).delivered):toBe(8)
			expect(session.view(3).complete):toBe(false)

			expect(session.lifecycle(3, "disconnect")):toBe(true)
			session.act(1, { kind = "collect", amount = 1 })
			expect(session.lifecycle(3, "rejoin")):toBe(true)
			expect(session.view(3).carried):toBe(0)

			session.act(3, { kind = "collect", amount = 2 })
			session.act(3, { kind = "deliver", amount = 2 })
			session.serve { kind = "tick" }
			for player = 1, session.players do
				expect(session.view(player).complete):toBe(true)
			end
			expect(session.facts().delivered):toBe(GOAL)
			session.note("delivered", GOAL)
		end,
	},
}

print(Core.format(run.report))
local failures = Players.failures(run)
if #failures > 0 then
	print(table.concat(failures, "\n"))
	process.exit(1)
end
