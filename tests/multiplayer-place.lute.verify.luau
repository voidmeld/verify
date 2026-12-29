--!strict

local Test = require "./harness"
local Brief = require "./brief"
local failure, find = Brief.failure, Brief.find
local describe, it, expect = Test.describe, Test.it, Test.expect
local boot = require "./multiplayer-fixture"
local W = require "./lib/input-world"
local ROLL, printed, names = W.ROLL, W.printed, W.names

describe("lifecycle of a multiplayer place", function()
	it("boots the server once and takes every client through the same stages", function(own)
		local stages: { string } = {}
		local place = boot(own, { ["server/roll.server.luau"] = ROLL }, {
			observe = function(stage, view)
				table.insert(stages, stage .. ":" .. view.actor)
			end,
		})
		expect(stages[1]):toBe "server:server"
		for _, actor in { "client-1", "client-2" } do
			local own_stages: { string } = {}
			for _, stage in stages do
				if string.find(stage, actor, 1, true) then
					table.insert(own_stages, stage)
				end
			end
			expect(own_stages):toEqual { "player:" .. actor, "client:" .. actor, "character:" .. actor }
			expect(place.client(actor).stage()):toBe "character"
		end
		expect(printed(place, "server")):toEqual { "+Ada", "+Bo" }
		expect(#place.server.scripts()):toBe(1)
	end)

	it("lets a client join late and shows it the state that built up before", function(own)
		local place = boot(own, {
			["server/roll.server.luau"] = ROLL,
			["client/roll.client.luau"] = ROLL .. [[
				for _, player in players:GetPlayers() do print("=" .. player.Name) end
				print("score", workspace:GetAttribute("Score"))
			]],
		})
		place.server.run(function()
			place.server.engine.service("Workspace"):SetAttribute("Score", 7)
		end)
		place.sleep(0.2)
		local late = place.join { name = "Cy", userId = 3 }
		expect(late.stage()):toBe "server"
		place.settle()
		expect(late.actor):toBe "client-3"
		expect(printed(place, "client-3")):toEqual { "=Cy", "=Ada", "=Bo", "score 7" }
		expect(printed(place, "client-1")):toEqual { "=Ada", "=Bo", "score nil", "+Cy" }
		expect(names(late.engine.service("Players"):GetChildren())):toEqual { "Ada", "Bo", "Cy" }
		expect(late.player.Character):toBe(late.engine.service("Workspace"):FindFirstChild "Cy")
		expect(find(late.engine.service "Workspace", "Ada"):FindFirstChild "Humanoid" == nil):toBe(false)
	end)

	it(
		"removes a leaving client from the server and the others, and gives a rejoining one a fresh client",
		function(own)
			local place = boot(own, {
				["server/roll.server.luau"] = ROLL .. [[
				players.PlayerAdded:Connect(function(player) player:SetAttribute("Visits", 1) end)
			]],
				["client/roll.client.luau"] = ROLL .. [[
				local State = require(game:GetService("ReplicatedStorage").State)
				State.count += 1
				print("count", State.count)
				game:GetService("RunService").Heartbeat:Connect(function() State.beats += 1 end)
			]],
				["shared/State.luau"] = "return { count = 0, beats = 0 }",
			})
			local bo = place.client "client-2"
			local old = bo.serverPlayer
			place.disconnect "client-2"
			place.sleep(0.1)
			expect(bo.stage()):toBe "disconnected"
			expect(old.Parent):toBe(nil)
			expect(place.server.engine.service("Workspace"):FindFirstChild "Bo"):toBe(nil)
			expect(place.client("client-1").engine.service("Workspace"):FindFirstChild "Bo"):toBe(nil)
			expect(printed(place, "server")):toEqual { "+Ada", "+Bo", "-Bo" }
			expect(printed(place, "client-1")):toEqual { "count 1", "-Bo" }
			expect(failure(function()
				place.client "client-2"
			end)):toBe "actor unavailable: client-2"
			expect(failure(function()
				bo.run(function() end)
			end)):toBe "actor unavailable: client-2"
			expect(bo.bridge.environment.liveConnections()):toBe(0)

			local back = place.rejoin "client-2"
			place.settle()
			expect(back.actor):toBe "client-2"
			expect(back.serverPlayer == old):toBe(false)
			expect(back.engine == bo.engine):toBe(false)
			expect(printed(place, "client-2")):toEqual { "count 1", "count 1" }
			expect(back.serverPlayer:GetAttribute "Visits"):toBe(1)
			expect(failure(function()
				place.rejoin "client-2"
			end)):toContain "client-2 is already connected"
			expect(failure(function()
				place.join { name = "Ada again", userId = 1 }
			end)):toContain "userId 1 is already connected"
		end
	)

	it("respawns with fresh character scripts, interface and pack, and stops the scripts of the old ones", function(own)
		local place = boot(own, {
			["character/body.client.luau"] = [[
				local player = game:GetService("Players").LocalPlayer
				print("body", script.Parent == player.Character)
				game:GetService("RunService").Heartbeat:Connect(function()
					player:SetAttribute("Bodies", (player:GetAttribute("Bodies") or 0) + 1)
				end)
			]],
			["gui/panel.client.luau"] = 'print("panel", script.Parent.Name)',
			["pack/tool.client.luau"] = 'print("tool", script.Parent.Name)',
		})
		local ada = place.client "client-1"
		expect(printed(place, "client-1")):toEqual { "tool Backpack", "body true", "panel PlayerGui" }
		local before = ada.player.Character
		ada.player:SetAttribute("Bodies", 0)
		place.step()
		expect(ada.player:GetAttribute "Bodies"):toBe(1)
		place.respawn "client-1"
		place.sleep(0.1)
		expect(ada.player.Character == before):toBe(false)
		expect(#printed(place, "client-1")):toBe(6)
		expect(#ada.playerGui:GetChildren()):toBe(1)
		ada.player:SetAttribute("Bodies", 0)
		place.step()
		expect(ada.player:GetAttribute "Bodies"):toBe(1)
		expect(printed(place, "client-2")):toEqual { "tool Backpack", "body true", "panel PlayerGui" }
	end)

	it("keeps interfaces with ResetOnSpawn off through a respawn", function(own)
		local place = boot(own, {}, nil, {
			StarterGui = {
				["$className"] = "StarterGui",
				Kept = { ["$className"] = "ScreenGui", ["$properties"] = { ResetOnSpawn = false } },
				Reset = { ["$className"] = "ScreenGui", ["$properties"] = { ResetOnSpawn = true } },
			},
		})
		local ada = place.client "client-1"
		local kept, reset = find(ada.playerGui, "Kept"), find(ada.playerGui, "Reset")
		place.respawn "client-1"
		place.sleep(0.1)
		expect(names(ada.playerGui:GetChildren())):toEqual { "Kept", "Reset" }
		expect(find(ada.playerGui, "Kept")):toBe(kept)
		expect(find(ada.playerGui, "Reset") == reset):toBe(false)
	end)

	it("reports a death on both sides and respawns after RespawnTime", function(own)
		local place = boot(own, {
			["character/body.client.luau"] = [[
				script.Parent:WaitForChild("Humanoid").Died:Connect(function() print("died here") end)
			]],
		})
		local ada = place.client "client-1"
		local server = place.server.engine
		server.service("Players").RespawnTime = 2
		local character = find(server.service "Workspace", "Ada")
		local humanoid = find(character, "Humanoid")
		local deaths = 0
		server.environment.event(humanoid, "Died"):Connect(function()
			deaths += 1
		end)
		place.server.run(function()
			humanoid.Health = 0
			humanoid.Health = -1
		end)
		place.sleep(1)
		expect(deaths):toBe(1)
		expect(printed(place, "client-1")):toEqual { "died here" }
		expect(ada.serverPlayer.Character):toBe(character)
		place.sleep(1.2)
		expect(ada.serverPlayer.Character == character):toBe(false)
		expect(find(server.service "Workspace", "Ada.Humanoid").Health):toBe(100)
	end)

	it("runs each script once on the side that its RunContext names, and again when it is enabled", function(own)
		local place = boot(own, {}, nil, {
			ReplicatedStorage = {
				["$className"] = "ReplicatedStorage",
				OnClient = { ["$path"] = "OnClient.server.luau", ["$properties"] = { RunContext = "Client" } },
				OnServer = { ["$path"] = "OnServer.server.luau", ["$properties"] = { RunContext = "Server" } },
				Legacy = { ["$path"] = "Legacy.server.luau" },
			},
			Workspace = {
				["$className"] = "Workspace",
				Later = {
					["$path"] = "Later.server.luau",
					["$properties"] = { RunContext = "Client", Enabled = false },
				},
			},
		}, {
			["OnClient.server.luau"] = "print('client context')",
			["OnServer.server.luau"] = "print('server context')",
			["Legacy.server.luau"] = "print('legacy')",
			["Later.server.luau"] = "print('later')",
		})
		expect(printed(place, "server")):toEqual { "server context" }
		expect(printed(place, "client-1")):toEqual { "client context" }
		place.server.run(function()
			find(place.server.engine.service "Workspace", "Later").Enabled = true
		end)
		place.sleep(0.1)
		expect(printed(place, "client-1")):toEqual { "client context", "later" }
		expect(printed(place, "client-2")):toEqual { "client context", "later" }
		expect(printed(place, "server")):toEqual { "server context" }
	end)

	it("leaves character loading to the server when CharacterAutoLoads is off", function(own)
		local place = boot(own, {
			["server/late.server.luau"] = [[
				local players = game:GetService("Players")
				players.CharacterAutoLoads = false
				players.PlayerAdded:Connect(function(player)
					task.wait(1)
					player:LoadCharacterAsync()
				end)
			]],
			["gui/panel.client.luau"] = 'print("panel")',
		})
		local ada = place.client "client-1"
		expect(ada.stage()):toBe "client"
		expect(ada.player.Character):toBe(nil)
		expect(printed(place, "client-1")):toEqual {}
		place.sleep(1.2)
		expect(ada.stage()):toBe "character"
		expect(printed(place, "client-1")):toEqual { "panel" }
	end)

	it("disconnects a kicked client at the end of the frame", function(own)
		local place = boot(own, { ["server/roll.server.luau"] = ROLL }, { keepLines = true })
		local bo = place.client "client-2"
		place.server.run(function()
			place.server.engine.environment.method(bo.serverPlayer, "Kick")(bo.serverPlayer, "bye")
		end)
		place.step()
		expect(#place.clients()):toBe(1)
		local ada = place.client "client-1"
		ada.engine.environment.scheduler.spawn(function()
			ada.engine.environment.method(ada.player, "Kick")(ada.player)
		end)
		place.step()
		expect(#place.clients()):toBe(0)
		expect(printed(place, "server")):toEqual { "+Ada", "+Bo", "-Bo", "-Ada" }
	end)
end)

return nil
