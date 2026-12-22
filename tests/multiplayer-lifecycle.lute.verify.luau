--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

type Instance = Roblox.Instance

local function find(root: Instance, path: string): Instance
	local current = root
	for name in string.gmatch(path, "[^%.]+") do
		current = assert(current:FindFirstChild(name), "missing " .. name .. " in " .. current:GetFullName())
	end
	return current
end

local function failure(body: () -> ()): string
	local ok, reason = pcall(function(): nil
		body()
		return nil
	end)
	expect(ok):toBe(false)
	return tostring(reason)
end

local function characterOf(place: Roblox.MultiplayerPlace, name: string): Instance
	return find(place.server.engine.service "Workspace", name)
end

local function caughtRefusal(place: Roblox.MultiplayerPlace)
	local ada = place.client "client-1"
	local remote = ada.engine.newInstance "RemoteEvent"
	remote.Name, remote.Parent = "Mine", ada.engine.service "ReplicatedStorage"
	pcall(ada.engine.environment.method(remote, "FireServer"), remote)
end

describe("settling a multiplayer place", function()
	it("waits for the new character after a respawn and after a death", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.1 } })
		place.server.engine.service("Players").RespawnTime = 1
		local ada = place.client "client-1"
		local first = ada.player.Character
		place.respawn "client-1"
		place.settle()
		local second = ada.player.Character
		expect(second ~= nil and second ~= first):toBe(true)
		expect(ada.engine.environment.isAlive(ada.engine.environment.assertInstance(second))):toBe(true)
		place.server.run(function()
			find(characterOf(place, "Ada"), "Humanoid").Health = 0
		end)
		expect(failure(function()
			place.settle(0.5)
		end)):toContain "client-1 waits for its respawn"
		place.settle()
		expect(ada.player.Character == second):toBe(false)
		expect(find(characterOf(place, "Ada"), "Humanoid").Health):toBe(100)
	end)

	it("settles a client whose character came while it was still loading", function(own)
		local stages: { string } = {}
		local place = boot(own, {
			["server/spawn.server.luau"] = [[
				local players = game:GetService("Players")
				players.CharacterAutoLoads = false
				players.PlayerAdded:Connect(function(player) player:LoadCharacterAsync() end)
			]],
			["gui/panel.client.luau"] = 'script:SetAttribute("Ran", true)',
		}, {
			observe = function(stage, view)
				if view.actor == "client-1" then
					table.insert(stages, stage)
				end
			end,
		})
		local ada = place.client "client-1"
		expect(stages):toEqual { "player", "client", "character" }
		expect(ada.player.Character ~= nil):toBe(true)
		expect(find(ada.playerGui, "panel"):GetAttribute "Ran"):toBe(true)
	end)

	it("spawns nobody after they left, and nobody twice", function(own)
		local place = boot(own, {})
		place.server.engine.service("Players").RespawnTime = 1
		for _, name in { "Ada", "Bo" } do
			place.server.run(function()
				find(characterOf(place, name), "Humanoid").Health = 0
			end)
		end
		place.step()
		place.disconnect "client-2"
		place.respawn "client-1"
		local character = characterOf(place, "Ada")
		place.sleep(2)
		expect(characterOf(place, "Ada")):toBe(character)
		expect(place.server.engine.service("Workspace"):FindFirstChild "Bo"):toBe(nil)
		expect(#place.lines()):toBe(0)
	end)

	it("keeps an interface that the server adds while it dresses the new character", function(own)
		local place = boot(
			own,
			{
				["server/a.server.luau"] = [[
				game:GetService("Players").PlayerAdded:Connect(function(player)
					player:WaitForChild("PlayerGui").ChildAdded:Connect(function(child)
						if child.Name == "Panel" then
							local extra = Instance.new("ScreenGui")
							extra.Name = "Extra"
							extra.Parent = player.PlayerGui
						end
					end)
				end)
			]],
			},
			nil,
			{
				StarterGui = { ["$className"] = "StarterGui", Panel = { ["$className"] = "ScreenGui" } },
			}
		)
		local ada = place.client "client-1"
		for _ = 1, 2 do
			expect(ada.playerGui:FindFirstChild "Extra" ~= nil):toBe(true)
			expect(#ada.playerGui:GetChildren()):toBe(#find(ada.serverPlayer, "PlayerGui"):GetChildren())
			place.respawn "client-1"
			place.settle()
		end
		expect(ada.playerGui:FindFirstChild "Extra" ~= nil):toBe(true)
	end)

	it("keeps every interface through a respawn when ResetPlayerGuiOnSpawn is off", function(own)
		local place = boot(own, { ["gui/panel.client.luau"] = "return" }, nil, {
			StarterGui = {
				["$className"] = "StarterGui",
				["$properties"] = { ResetPlayerGuiOnSpawn = false },
				Panel = { ["$className"] = "ScreenGui" },
			},
		})
		local ada = place.client "client-1"
		local panel = find(ada.playerGui, "Panel")
		local own_screen = ada.engine.newInstance "ScreenGui"
		own_screen.Name, own_screen.Parent = "Own", ada.playerGui
		place.respawn "client-1"
		place.settle()
		expect(find(ada.playerGui, "Panel")):toBe(panel)
		expect(find(ada.playerGui, "Own")):toBe(own_screen)
	end)
end)

describe("run and close of a multiplayer place", function()
	it("raise a refusal that the code caught", function(own)
		local place = boot(own, {})
		expect(failure(function()
			place.client("client-1").run(function()
				caughtRefusal(place)
			end)
		end)):toContain "client-1: unsupported_remote: ReplicatedStorage.Mine exists only on client-1"
		place.step()
		caughtRefusal(place)
		expect(failure(place.close)):toContain "Mine exists only on client-1"
		expect(place.server.bridge.accounting().connections):toBe(0)
	end)

	it("stop the work that a body started on a client who left", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		local scheduler = ada.engine.environment.scheduler
		local ran = 0
		ada.run(function()
			scheduler.delay(0.1, function()
				ran += 1
			end)
		end)
		place.sleep(0.2)
		expect(ran):toBe(1)
		ada.run(function()
			scheduler.delay(0.1, function()
				ran += 1
			end)
		end)
		place.disconnect "client-1"
		place.sleep(0.2)
		expect(ran):toBe(1)
	end)

	it("cancel a body that did not finish in time or whose client left", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		local turns = 0
		local function forever()
			while true do
				ada.engine.environment.scheduler.wait(0.05)
				turns += 1
			end
		end
		expect(failure(function()
			ada.run(forever, 0.2)
		end)):toContain "client-1 did not finish within 0.2 simulated seconds"
		local before = turns
		expect(before):toBeGreaterThan(1)
		place.sleep(1)
		expect(turns):toBe(before)
		local bo = place.client "client-2"
		bo.engine.environment.scheduler.delay(0.1, function()
			bo.engine.environment.method(bo.player, "Kick")(bo.player)
		end)
		expect(failure(function()
			bo.run(function()
				bo.engine.environment.scheduler.wait(5)
			end)
		end)):toContain "actor disconnected: client-2"
	end)

	it("raise for a call that waits outside run, and not stop the program", function(own)
		local place = boot(own, {
			["server/ask.server.luau"] = [[
				local ask = Instance.new("RemoteFunction")
				ask.Name = "Ask"
				ask.OnServerInvoke = function(player) return player.Name end
				ask.Parent = game:GetService("ReplicatedStorage")
			]],
		})
		local ada = place.client "client-1"
		local ask = find(ada.engine.service "ReplicatedStorage", "Ask")
		local function invoke(): unknown
			return (ada.engine.environment.method(ask, "InvokeServer")(ask))
		end
		expect(failure(function()
			invoke()
		end)):toContain "outside_place: this call waits for the place, so make it inside run"
		expect((ada.run(invoke))):toBe "Ada"
	end)

	it("stop the scripts and timers of a client that left", function(own)
		local place = boot(own, {
			["client/tick.client.luau"] = [[
				while true do
					task.wait(0.05)
					print("turn")
				end
			]],
		})
		local bo = place.client "client-2"
		place.sleep(0.5)
		local before = #bo.engine.diagnostics
		expect(before):toBeGreaterThan(3)
		for _ = 1, 50 do
			bo.engine.environment.scheduler.delay(100, print)
		end
		place.disconnect "client-2"
		place.sleep(0.5)
		expect(#bo.engine.diagnostics):toBe(before)
		expect(place.server.engine.environment.scheduler.pending()):toBeLessThan(50)
		place.server.engine.service("Workspace"):SetAttribute("After", 1)
		place.step()
		expect(bo.engine.service("Workspace"):GetAttribute "After"):toBe(nil)
		expect(bo.bridge.accounting().connections):toBe(0)
	end)

	it("give the server the join data of each player", function(own)
		local place = boot(own, {
			["server/party.server.luau"] = [[
				game:GetService("Players").PlayerAdded:Connect(function(player)
					local data = player:GetJoinData()
					player:SetAttribute("Party", data.TeleportData and data.TeleportData.party or "none")
				end)
			]],
		}, {
			clients = {
				{ name = "Ada", userId = 1, joinData = { SourcePlaceId = 7, TeleportData = { party = "red" } } },
				{ name = "Bo", userId = 2 },
			},
		})
		local ada, bo = place.client "client-1", place.client "client-2"
		expect({ ada.player:GetAttribute "Party", bo.player:GetAttribute "Party" }):toEqual { "red", "none" }
	end)

	it("lay interfaces out in each frame, unless layoutEachFrame is off", function(own)
		for _, each in { true, false } do
			local place = boot(own, {}, { layoutEachFrame = each })
			local ada = place.client "client-1"
			local screen, box = ada.engine.newInstance "ScreenGui", ada.engine.newInstance "Frame"
			box.Parent, screen.Parent = screen, ada.playerGui
			place.step()
			local seen: { unknown } = {}
			ada.engine.environment.event(box, "Changed"):Connect(function(name)
				if name == "AbsoluteSize" then
					table.insert(seen, name)
				end
			end)
			ada.run(function()
				box.Size = ada.engine.datatypes.UDim2.fromOffset(80, 20)
			end)
			place.step()
			expect(#seen):toBe(if each then 1 else 0)
			expect(tostring(box.AbsoluteSize)):toBe "80, 20"
		end
	end)
end)

return nil
