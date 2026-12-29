--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Roblox = require "../src/roblox"
local Remotes = require "../src/roblox/multiplayer-remotes"
local boot = require "./multiplayer-fixture"
local W = require "./lib/input-world"
local REMOTES, printed, message, remote, call = W.REMOTES, W.printed, W.failMsg, W.remote, W.rcall

local function refusal(place: Roblox.MultiplayerPlace): string
	return message(pcall(function(): nil
		place.step()
		return nil
	end))
end

describe("remotes of a multiplayer place", function()
	it("delivers FireServer with its player, FireClient to one client and FireAllClients to all", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES .. [[
				storage.Event.OnServerEvent:Connect(function(player, ...)
					print(player.Name, select("#", ...), ...)
					storage.Event:FireClient(player, "one", player.Name)
				end)
			]],
			["client/b.client.luau"] = [[
				game:GetService("ReplicatedStorage"):WaitForChild("Event").OnClientEvent:Connect(function(...)
					print(...)
				end)
			]],
		})
		call(place.client "client-2", "Event", "FireServer", "hi", nil, 3, nil)
		place.sleep(0.1)
		call(place.server, "Event", "FireAllClients", "all")
		place.sleep(0.1)
		expect(printed(place, "server")):toEqual { "Bo 4 hi nil 3 nil" }
		expect(printed(place, "client-1")):toEqual { "all" }
		expect(printed(place, "client-2")):toEqual { "one Bo", "all" }
	end)

	it("takes one frame each way and applies server state before the events of the same frame", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES .. [[
				storage:SetAttribute("Value", 0)
				storage.Event.OnServerEvent:Connect(function(player)
					storage:SetAttribute("Value", 1)
					storage.Event:FireClient(player)
					storage:SetAttribute("Value", 2)
				end)
			]],
			["client/b.client.luau"] = [[
				local storage = game:GetService("ReplicatedStorage")
				storage:GetAttributeChangedSignal("Value"):Connect(function() print("value", storage:GetAttribute("Value")) end)
				storage:WaitForChild("Event").OnClientEvent:Connect(function() print("event", storage:GetAttribute("Value")) end)
			]],
		})
		local ada = place.client "client-1"
		local object = remote(ada, "Event")
		ada.engine.environment.method(object, "FireServer")(object)
		place.step()
		expect(printed(place, "client-1")):toEqual {}
		place.step()
		expect(printed(place, "client-1")):toEqual { "value 2", "event 2" }
	end)

	it("copies tables, drops metatables and functions, and maps instances by identity", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES .. [[
				local hidden = Instance.new("Folder")
				hidden.Name = "Hidden"
				hidden.Parent = game:GetService("ServerStorage")
				storage.Ask.OnServerInvoke = function(player, what, value)
					if what == "mutate" then value.list[1] = "changed" return value end
					if what == "same" then return value == player, value == game.Players:FindFirstChild(player.Name) end
					if what == "local" then return value == nil end
					if what == "keys" then return typeof(next(value)), next(value) end
					return hidden, storage.Event, workspace
				end
			]],
		})
		local ada = place.client "client-1"
		local source = setmetatable({ list = { "kept" }, call = function() end }, { __index = { inherited = true } })
		local answer = call(ada, "Ask", "InvokeServer", "mutate", source)
		expect(answer):toEqual { list = { "changed" } }
		expect(source.list):toEqual { "kept" }
		expect({ call(ada, "Ask", "InvokeServer", "same", ada.player) }):toEqual { true, true }
		local created = ada.engine.newInstance "Folder"
		created.Parent = ada.engine.service "Workspace"
		expect(call(ada, "Ask", "InvokeServer", "local", created)):toBe(true)
		expect({ call(ada, "Ask", "InvokeServer", "keys", { [remote(ada, "Event")] = true }) }):toEqual {
			"string",
			"<Instance> (Event)",
			true,
		}
		local hidden, event, workspace = call(ada, "Ask", "InvokeServer", "instances")
		expect(hidden):toBe(nil)
		expect(event):toBe(remote(ada, "Event"))
		expect(workspace):toBe(ada.engine.service "Workspace")
	end)

	it("refuses arguments whose engine conversion is not modelled, even inside a pcall", function(own)
		local place = boot(own, { ["server/a.server.luau"] = REMOTES }, { keepLines = true })
		local ada = place.client "client-1"
		local object = remote(ada, "Event")
		local fire = ada.engine.environment.method(object, "FireServer")
		local mixed: { [unknown]: unknown } = { 1, name = "x" }
		local cases: { { unknown } } = {
			{ mixed, "both numeric and named keys" },
			{ { [5] = "a" }, "a numeric table with gaps" },
			{ { 1, function() end }, "a function inside an array" },
			{ coroutine.create(function() end), "a thread cannot cross a remote" },
			{ { [{}] = 1 }, "a table as a table key" },
		}
		for _, case in cases do
			local text = message(pcall(fire, object, case[1]))
			expect(text):toContain "unsupported_remote_argument"
			expect(text):toContain(tostring(case[2]))
			expect(refusal(place)):toContain("client-1: " .. text)
		end
		local cycle: { [string]: unknown } = {}
		cycle.self = cycle
		expect(message(pcall(fire, object, cycle))):toContain "tables cannot be cyclic"
		place.step()
	end)

	it("returns and raises through RemoteFunctions in both directions while either side yields", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES .. [[
				storage.Ask.OnServerInvoke = function(player, value)
					task.wait(0.1)
					if value == "fail" then error("server said no", 0) end
					return player.Name, value, nil
				end
			]],
			["client/b.client.luau"] = [[
				local player = game:GetService("Players").LocalPlayer
				game:GetService("ReplicatedStorage"):WaitForChild("Ask").OnClientInvoke = function(value)
					task.wait(0.1)
					if value == "fail" then error("client said no", 0) end
					return player.Name .. value
				end
			]],
		})
		local bo = place.client "client-2"
		local results = table.pack(call(bo, "Ask", "InvokeServer", "ping"))
		expect({ results.n, results[1], results[2] }):toEqual { 3, "Bo", "ping" }
		expect(message(pcall(call, bo, "Ask", "InvokeServer", "fail"))):toContain "server said no"
		expect(call(place.server, "Ask", "InvokeClient", bo.serverPlayer, "!")):toBe "Bo!"
		expect(message(pcall(call, place.server, "Ask", "InvokeClient", bo.serverPlayer, "fail"))):toContain "client said no"
	end)

	it("queues reliable events and invocations until a handler exists, in order, up to a limit", function(own)
		local place = boot(own, { ["server/a.server.luau"] = REMOTES }, { keepLines = true })
		local ada = place.client "client-1"
		for index = 1, 3 do
			call(ada, "Event", "FireServer", index)
		end
		place.sleep(0.1)
		local answered: unknown = nil
		local ask = remote(ada, "Ask")
		ada.engine.environment.scheduler.spawn(function()
			answered = ada.engine.environment.method(ask, "InvokeServer")(ask, 4)
		end)
		place.sleep(0.1)
		expect(answered):toBe(nil)
		local received: { unknown } = {}
		place.server.engine.environment
			.event(remote(place.server, "Event"), "OnServerEvent")
			:Connect(function(_player, value)
				table.insert(received, value)
			end)
		remote(place.server, "Ask").OnServerInvoke = function(_player: unknown, value: number): number
			return value * 10
		end
		place.sleep(0.1)
		expect(received):toEqual { 1, 2, 3 }
		expect(answered):toBe(40)
		local target = remote(ada, "Event")
		ada.run(function()
			for _ = 1, Remotes.QUEUE_LIMIT + 2 do
				local fire = ada.engine.environment.method(target, "FireServer")
				fire(target, 1)
			end
		end)
		expect(#place.lines()):toBe(0)
		place.sleep(0.1)
		expect(#received):toBe(3 + Remotes.QUEUE_LIMIT + 2)
		local client = remote(ada, "Event")
		place.server.run(function()
			local object = remote(place.server, "Event")
			for _ = 1, Remotes.QUEUE_LIMIT + 2 do
				place.server.engine.environment.method(object, "FireClient")(object, ada.serverPlayer)
			end
		end)
		place.sleep(0.1)
		expect(#place.lines()):toBe(2)
		expect(place.lines()[2]):toContain "did you forget to implement OnClientEvent? (2 events dropped)"
		local late = 0
		ada.engine.environment.event(client, "OnClientEvent"):Connect(function()
			late += 1
		end)
		place.step()
		expect(late):toBe(Remotes.QUEUE_LIMIT)
	end)

	it("never queues unreliable events, drops oversized ones and refuses a size it cannot judge", function(own)
		local place = boot(own, { ["server/a.server.luau"] = REMOTES }, { keepLines = true })
		local ada = place.client "client-1"
		call(place.server, "Loose", "FireAllClients", "early")
		place.sleep(0.1)
		expect(ada.network().discarded):toBe(1)
		local received: { unknown } = {}
		ada.engine.environment.event(remote(ada, "Loose"), "OnClientEvent"):Connect(function(value)
			table.insert(received, value)
		end)
		call(place.server, "Loose", "FireAllClients", "small")
		call(place.server, "Loose", "FireAllClients", string.rep("x", 1001))
		place.sleep(0.1)
		expect(received):toEqual { "small" }
		local object = remote(place.server, "Loose")
		local fire = place.server.engine.environment.method(object, "FireAllClients")
		expect(message(pcall(fire, object, string.rep("x", 998)))):toContain "an unreliable payload of between 998 and 1004 bytes"
		expect(refusal(place)):toContain "server: unsupported_remote_argument"
	end)

	it("raises on the wrong side, for a value that is not a player and for a remote the other side lacks", function(own)
		local place = boot(own, { ["server/a.server.luau"] = REMOTES }, { keepLines = true })
		local ada = place.client "client-1"
		expect(message(pcall(call, place.server, "Event", "FireServer"))):toBe "FireServer can only be called from the client"
		expect(message(pcall(call, ada, "Event", "FireAllClients"))):toBe "FireAllClients can only be called from the server"
		expect(message(pcall(call, ada, "Ask", "InvokeClient", ada.player))):toBe "InvokeClient can only be called from the server"
		expect(message(pcall(call, place.server, "Event", "FireClient", "Ada"))):toBe "FireClient: player argument must be a Player object"
		local own_remote = ada.engine.newInstance "RemoteEvent"
		own_remote.Name = "Mine"
		own_remote.Parent = ada.engine.service "ReplicatedStorage"
		local fire = ada.engine.environment.method(own_remote, "FireServer")
		expect(message(pcall(fire, own_remote))):toContain "Mine exists only on client-1"
		expect(refusal(place)):toContain "unsupported_remote"
		local stored = place.server.engine.newInstance "RemoteEvent"
		stored.Parent = place.server.engine.service "ServerStorage"
		local all = place.server.engine.environment.method(stored, "FireAllClients")
		expect(message(pcall(all, stored))):toContain "is not in a container that replicates to client-1"
		expect(refusal(place)):toContain "unsupported_remote"
		place.step()
	end)

	it("delivers an array whose instance the receiver lacks, with the later events of the frame", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES,
			["client/b.client.luau"] = [[
				game:GetService("ReplicatedStorage"):WaitForChild("Event").OnClientEvent:Connect(function(value)
					print(#value, value[1], value[2], value[3])
				end)
			]],
		}, { network = { delaySeconds = 0.05 } })
		local part = place.server.engine.newInstance "Part"
		part.Parent = place.server.engine.service "ServerStorage"
		local event = remote(place.server, "Event")
		local fire = place.server.engine.environment.method(event, "FireAllClients")
		place.server.engine.environment.scheduler.defer(function()
			fire(event, { 1, part, 3 })
			fire(event, { 4, 5 })
		end)
		place.sleep(0.2)
		expect(printed(place, "client-1")):toEqual { "3 1 nil 3", "2 4 5 nil" }
		expect(printed(place, "client-2")):toEqual { "3 1 nil 3", "2 4 5 nil" }
	end)

	it("runs an invocation handler as the script that set it, until that script goes", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES,
			["character/b.client.luau"] = [[
				local ask = game:GetService("ReplicatedStorage"):WaitForChild("Ask")
				ask.OnClientInvoke = function(text)
					if text == "wait" then
						task.wait(10)
					end
					task.spawn(function()
						while true do
							task.wait(0.05)
							print("loop")
						end
					end)
					return text .. "!"
				end
			]],
		})
		local ada = place.client "client-1"
		expect(call(place.server, "Ask", "InvokeClient", ada.serverPlayer, "a")):toBe "a!"
		place.sleep(0.2)
		expect(#printed(place, "client-1")):toBeGreaterThan(1)
		local waiting = ""
		place.server.engine.environment.scheduler.spawn(function()
			local ask = remote(place.server, "Ask")
			local invoke = place.server.engine.environment.method(ask, "InvokeClient")
			waiting = message(pcall(invoke, ask, ada.serverPlayer, "wait"))
		end)
		place.sleep(0.1)
		place.respawn "client-1"
		place.settle()
		local before = #printed(place, "client-1")
		place.sleep(0.5)
		expect(#printed(place, "client-1")):toBe(before)
		expect(waiting):toContain "Script that implemented this callback has been destroyed"
		expect(call(place.server, "Ask", "InvokeClient", ada.serverPlayer, "b")):toBe "b!"
	end)

	it("stops a BindableFunction callback with the script that set it", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = [[
				local ask = Instance.new("BindableFunction")
				ask.Name = "Ask"
				ask.Parent = game:GetService("ServerStorage")
				ask.OnInvoke = function(value)
					return value + 1
				end
			]],
			["server/b.server.luau"] = [[
				local ask = game:GetService("ServerStorage"):WaitForChild("Ask")
				print(ask:Invoke(1))
				script.Parent.a:Destroy()
				print(pcall(ask.Invoke, ask, 1))
			]],
		})
		place.sleep(0.1)
		local lines = printed(place, "server")
		expect(#lines):toBe(2)
		expect(lines[1]):toBe "2"
		expect(lines[2]):toContain "Script that implemented this callback has been destroyed"
	end)

	it("fails a server invocation when its client disconnects", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = REMOTES,
			["client/b.client.luau"] = [[
				game:GetService("ReplicatedStorage"):WaitForChild("Ask").OnClientInvoke = function() task.wait(100) end
			]],
		})
		local ada = place.client "client-1"
		local object = remote(place.server, "Ask")
		local outcome: { unknown } = {}
		place.server.engine.environment.scheduler.spawn(function()
			local invoke = place.server.engine.environment.method(object, "InvokeClient")
			outcome = { pcall(invoke, object, ada.serverPlayer) }
		end)
		place.sleep(0.2)
		expect(#outcome):toBe(0)
		place.disconnect "client-1"
		place.step()
		expect(outcome[1]):toBe(false)
		expect(tostring(outcome[2])):toContain "disconnected during the remote function call"
	end)
end)

return nil
