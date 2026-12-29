--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"
local W = require "./lib/input-world"
type Own = (() -> ...unknown) -> ()
local REMOTES, printed, message, remote, call = W.REMOTES, W.printed, W.failMsg, W.remote, W.rcall

describe("network conditions of a multiplayer place", function()
	local CHATTER = REMOTES
		.. [[
		storage.Event.OnServerEvent:Connect(function(player, index) print("R" .. player.Name .. index) end)
		storage.Loose.OnServerEvent:Connect(function(player, index) print("U" .. player.Name .. index) end)
	]]

	local SPEAKER = [[
		local storage = game:GetService("ReplicatedStorage")
		local event, loose = storage:WaitForChild("Event"), storage:WaitForChild("Loose")
		for index = 1, 12 do
			event:FireServer(index)
			loose:FireServer(index)
			task.wait(0.05)
		end
	]]

	local function trace(own: Own, network: Roblox.MultiplayerNetwork?): { string }
		local place = boot(
			own,
			{ ["server/a.server.luau"] = CHATTER, ["client/b.client.luau"] = SPEAKER },
			{ network = network }
		)
		place.sleep(2)
		return printed(place, "server")
	end

	local function only(lines: { string }, prefix: string): { number }
		local found: { number } = {}
		for _, line in lines do
			if string.sub(line, 1, #prefix) == prefix then
				table.insert(found, assert(tonumber(string.sub(line, #prefix + 1))))
			end
		end
		return found
	end

	local function ordered(values: { number }): boolean
		for index = 2, #values do
			if values[index] <= values[index - 1] then
				return false
			end
		end
		return true
	end

	it("repeats a run exactly and changes the arrival order with the seed", function(own)
		local jitter: Roblox.MultiplayerNetwork = { seed = 7, delaySeconds = { minimum = 0, maximum = 0.3 } }
		local first, second = trace(own, jitter), trace(own, jitter)
		expect(second):toEqual(first)
		local other = trace(own, { seed = 8, delaySeconds = { minimum = 0, maximum = 0.3 } })
		expect(#other):toBe(#first)
		expect(table.concat(other) == table.concat(first)):toBe(false)
	end)

	it("reorders unreliable events under jitter and never reorders reliable ones from one client", function(own)
		local lines = trace(own, { seed = 7, delaySeconds = { minimum = 0, maximum = 0.3 } })
		for _, name in { "Ada", "Bo" } do
			local reliable, loose = only(lines, "R" .. name), only(lines, "U" .. name)
			expect({ #reliable, #loose }):toEqual { 12, 12 }
			expect(ordered(reliable)):toBe(true)
			expect(ordered(loose)):toBe(false)
		end
	end)

	it("loses only unreliable events and holds every message for the delay", function(own)
		local lines = trace(own, { seed = 3, unreliableLoss = 0.5 })
		expect(#only(lines, "RAda")):toBe(12)
		local kept = #only(lines, "UAda")
		expect(kept > 0):toBe(true)
		expect(kept < 12):toBe(true)
		local place = boot(own, { ["server/a.server.luau"] = REMOTES }, { network = { delaySeconds = 0.5 } })
		local at = 0
		place.server.engine.environment.event(remote(place.server, "Event"), "OnServerEvent"):Connect(function()
			at = place.now()
		end)
		local sent = place.now()
		call(place.client "client-1", "Event", "FireServer")
		place.sleep(1)
		expect(at - sent):toBeNear(0.5, 0.02)
	end)

	it("keeps the order of events that arrive before their remote does", function(own)
		for _, seed in { 1, 2, 114, 120, 148 } do
			local place = boot(own, {
				["server/a.server.luau"] = [[
					task.wait(1)
					local event = Instance.new("RemoteEvent")
					event.Name = "Event"
					event.Parent = game:GetService("ReplicatedStorage")
					for index = 1, 6 do
						event:FireAllClients(index)
						task.wait(0.05)
					end
				]],
				["client/b.client.luau"] = [[
					game:GetService("ReplicatedStorage"):WaitForChild("Event").OnClientEvent:Connect(print)
				]],
			}, {
				clients = { { name = "Ada", userId = 1 } },
				network = { seed = seed, delaySeconds = { minimum = 0, maximum = 0.5 } },
			})
			place.sleep(2)
			expect(printed(place, "client-1")):toEqual { "1", "2", "3", "4", "5", "6" }
		end
	end)

	it("keeps the order of events that a client gets while it still loads", function(own)
		for seed = 1, 8 do
			local place = boot(own, {
				["server/a.server.luau"] = REMOTES .. [[
					local index = 0
					game:GetService("RunService").Heartbeat:Connect(function()
						index += 1
						storage.Event:FireAllClients(index)
					end)
				]],
				["client/b.client.luau"] = [[
					local last = nil
					game:GetService("ReplicatedStorage"):WaitForChild("Event").OnClientEvent:Connect(function(index)
						if last and index ~= last + 1 then
							print("got", index, "after", last)
						end
						last = index
					end)
				]],
			}, {
				clients = { { name = "Ada", userId = 1 } },
				network = { seed = seed, delaySeconds = { minimum = 0, maximum = 0.2 } },
			})
			place.sleep(1)
			expect(printed(place, "client-1")):toEqual {}
		end
	end)

	it("applies the conditions of one client to that client alone", function(own)
		local place = boot(own, { ["server/a.server.luau"] = REMOTES }, {
			clients = { { name = "Ada", userId = 1 }, { name = "Bo", userId = 2, network = { delaySeconds = 0.4 } } },
		})
		local arrivals: { string } = {}
		for _, client in place.clients() do
			client.engine.environment.event(remote(client, "Event"), "OnClientEvent"):Connect(function()
				table.insert(arrivals, client.actor)
			end)
		end
		call(place.server, "Event", "FireAllClients")
		place.sleep(0.1)
		expect(arrivals):toEqual { "client-1" }
		place.sleep(0.5)
		expect(arrivals):toEqual { "client-1", "client-2" }
	end)

	it("refuses invalid conditions", function(own)
		local function conditions(network: Roblox.MultiplayerNetwork): string
			return message(pcall(function(): unknown
				return boot(own, {}, { network = network })
			end))
		end
		expect(conditions { delaySeconds = -1 }):toContain "delaySeconds must be a finite range"
		expect(conditions { delaySeconds = { minimum = 1, maximum = 0 } }):toContain "delaySeconds must be a finite range"
		expect(conditions { unreliableLoss = 2 }):toContain "unreliableLoss must be between zero and one"
	end)
end)

return nil
