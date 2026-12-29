--!strict

local Test = require "./harness"
local Brief = require "./brief"
local find = Brief.find
local describe, it, expect = Test.describe, Test.it, Test.expect
local Lute = require "../src/lute"
local Replication = require "../src/roblox/multiplayer-replication"
local boot = require "./multiplayer-fixture"
local W = require "./lib/input-world"
local ws, rs, make, call, cf, raises = W.ws, W.rs, W.mk, W.call, W.cf, W.raisesIn

describe("server state in a multiplayer place", function()
	it("replicates creation, properties, attributes, tags, references, moves and removal", function(own)
		local place = boot(own, {})
		local server, ada = place.server, place.client "client-1"
		local model = make(server, "Model", "Crate")
		local part = make(server, "Part", "Lid", model)
		part.Anchored, part.CFrame = true, cf(server, 1, 2, 3)
		part:SetAttribute("Weight", 4)
		part:AddTag "Heavy"
		model.PrimaryPart, model.Parent = part, ws(server)
		local pointer = make(server, "ObjectValue", "Pointer", rs(server))
		pointer.Value = part
		expect(ws(ada):FindFirstChild "Crate"):toBe(nil)
		place.step()
		place.step()
		local copy = find(ws(ada), "Crate")
		local lid = find(copy, "Lid")
		assert(
			copy ~= model
				and copy.PrimaryPart == lid
				and lid.CFrame == cf(server, 1, 2, 3)
				and lid:GetAttribute "Weight" == 4
				and lid:HasTag "Heavy"
				and lid.Anchored == true
				and find(rs(ada), "Pointer").Value == lid
		)

		local changes: { unknown } = {}
		lid:GetPropertyChangedSignal("Transparency"):Connect(function()
			table.insert(changes, lid.Transparency)
		end)
		part.Transparency = 0.25
		part.Transparency = 0.5
		part:RemoveTag "Heavy"
		part:SetAttribute("Weight", nil)
		pointer.Value = nil
		place.step()
		place.step()
		expect(changes):toEqual { 0.5 }
		assert(not lid:HasTag "Heavy" and lid:GetAttribute "Weight" == nil and find(rs(ada), "Pointer").Value == nil)

		local folder = make(server, "Folder", "Shelf", ws(server))
		model.Parent = folder
		place.sleep(0.05)
		expect(find(ws(ada), "Shelf.Crate")):toBe(copy)

		model.Parent = server.engine.service "ServerStorage"
		place.sleep(0.05)
		assert(copy.Parent == nil and ada.engine.environment.isAlive(copy))
		model.Parent = folder
		place.sleep(0.05)
		local again = find(ws(ada), "Shelf.Crate")
		expect(again):toBe(copy)
		folder:Destroy()
		place.sleep(0.05)
		assert(not ada.engine.environment.isAlive(again) and not server.engine.environment.isAlive(model))
	end)

	it("clears what the server cleared before the client finished loading", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.2 } })
		local note = make(place.server, "StringValue", "Note")
		note.Value = "early"
		note:SetAttribute("Early", 1)
		note:AddTag "Early"
		note.Parent = place.server.engine.service "ReplicatedFirst"
		place.join { name = "Cy", userId = 3 }
		place.sleep(0.3)
		local cy = place.client "client-3"
		assert(find(cy.engine.service "ReplicatedFirst", "Note"):GetAttribute "Early" == 1 and cy.stage() == "player")
		note:SetAttribute("Early", nil)
		note:RemoveTag "Early"
		note.Value, note.Parent = "", rs(place.server)
		place.settle()
		local copy = find(rs(cy), "Note")
		assert(copy:GetAttribute "Early" == nil and not copy:HasTag "Early" and copy.Value == "")
	end)

	it("applies the rest of a frame after one change that it refuses", function(own)
		local place = boot(own, {})
		local image = make(place.server, "ImageLabel", "Image", rs(place.server))
		local value = make(place.server, "IntValue", "Later", rs(place.server))
		place.sleep(0.05)
		image.ImageContent = place.server.engine.datatypes.Content.fromObject(place.server.engine.newInstance "Folder")
		value.Value = 4
		expect(raises(place.server, function()
			place.server.engine.environment.scheduler.wait()
		end)):toContain "server: unsupported_replication: ReplicatedStorage.Image.ImageContent holds Content backed by an object"
		place.sleep(0.05)
		for _, client in place.clients() do
			expect(find(rs(client), "Later").Value):toBe(4)
		end
	end)

	it("returns the same instance to a client when it comes back from the server storage", function(own)
		local place = boot(own, {})
		local crate = make(place.server, "Model", "Crate", ws(place.server))
		local lid = make(place.server, "Part", "Lid", crate)
		place.sleep(0.05)
		local ada = place.client "client-1"
		local copy = find(ws(ada), "Crate")
		crate.Parent = place.server.engine.service "ServerStorage"
		place.sleep(0.05)
		expect(copy.Parent):toBe(nil)
		lid.Name = "Top"
		crate:SetAttribute("Seen", true)
		crate.Parent = ws(place.server)
		place.sleep(0.05)
		assert(
			find(ws(ada), "Crate") == copy
				and copy:GetAttribute "Seen" == true
				and #copy:GetChildren() == 1
				and find(copy, "Top").ClassName == "Part"
		)
	end)

	it("keeps an instance that moves under a parent which entered later in the same frame", function(own)
		local place = boot(own, {})
		local lid, crate = make(place.server, "Part", "Lid"), make(place.server, "Model", "Crate")
		place.server.run(function()
			lid.Parent, crate.Parent = ws(place.server), ws(place.server)
			lid.Parent = crate
		end)
		place.sleep(0.05)
		place.join { name = "Cy", userId = 3 }
		place.settle()
		for _, client in place.clients() do
			assert(find(ws(client), "Crate.Lid").ClassName == "Part" and ws(client):FindFirstChild "Lid" == nil)
		end
		place.server.run(function()
			local box = make(place.server, "Model", "Box")
			lid.Parent = ws(place.server)
			crate:Destroy()
			box.Parent, lid.Parent = ws(place.server), box
		end)
		place.sleep(0.05)
		for _, client in place.clients() do
			assert(find(ws(client), "Box.Lid").ClassName == "Part" and ws(client):FindFirstChild "Crate" == nil)
		end
	end)

	it("shows an interface that the server adds in CharacterAdded to its player alone", function(own)
		local place = boot(own, {
			["server/hud.server.luau"] = [[
				game:GetService("Players").PlayerAdded:Connect(function(player)
					player.CharacterAdded:Connect(function()
						local hud = Instance.new("ScreenGui")
						hud.Name = "Hud" .. player.Name
						Instance.new("TextLabel", hud).Name = "Score"
						hud.Parent = player:WaitForChild("PlayerGui")
					end)
				end)
			]],
		})
		place.sleep(0.05)
		local ada, bo = place.client "client-1", place.client "client-2"
		assert(
			find(ada.playerGui, "HudAda.Score").ClassName == "TextLabel"
				and find(bo.playerGui, "HudBo.Score").ClassName == "TextLabel"
				and ada.playerGui:FindFirstChild "HudBo" == nil
				and ada.serverPlayer:FindFirstChild("HudAda", true) ~= nil
		)
	end)

	it("keeps following instances that the project mounted before any client joined", function(own)
		local place = boot(own, { ["shared/Settings.luau"] = "return 1" }, nil, {
			Workspace = {
				["$className"] = "Workspace",
				Lamp = { ["$className"] = "Folder", ["$attributes"] = { Lit = false } },
			},
		})
		find(ws(place.server), "Lamp"):SetAttribute("Lit", true)
		find(rs(place.server), "Settings"):SetAttribute("Mode", "night")
		place.server.engine.service("Lighting").ClockTime = 3
		place.sleep(0.05)
		for _, client in place.clients() do
			assert(
				find(ws(client), "Lamp"):GetAttribute "Lit" == true
					and find(rs(client), "Settings"):GetAttribute "Mode" == "night"
					and client.engine.service("Lighting").ClockTime == 3
			)
		end
	end)

	it("keeps server containers and server scripts off the clients", function(own)
		local place = boot(own, {
			["server/Logic.server.luau"] = "",
			["storage/Secret.luau"] = "return 1",
			["shared/Common.luau"] = "return 1",
		})
		for _, client in place.clients() do
			assert(
				#client.engine.service("ServerScriptService"):GetChildren() == 0
					and #client.engine.service("ServerStorage"):GetChildren() == 0
					and #rs(client):GetChildren() == 1
			)
		end
	end)

	it("copies a parent before its children, as code that needs WaitForChild must expect", function(own)
		local place = boot(own, {
			["client/watch.client.luau"] = [[
				workspace.ChildAdded:Connect(function(child)
					if child.Name ~= "Crate" then return end
					script:SetAttribute("Early", child:FindFirstChild("Lid") ~= nil)
					script:SetAttribute("Late", child:WaitForChild("Lid").Name)
				end)
			]],
		})
		place.server.run(function()
			local model = make(place.server, "Model", "Crate")
			make(place.server, "Part", "Lid", model)
			model.Parent = ws(place.server)
		end)
		place.sleep(0.05)
		local source = find(place.client("client-1").player, "PlayerScripts.watch")
		expect({ source:GetAttribute "Early", source:GetAttribute "Late" }):toEqual { false, "Lid" }
	end)

	it("sends ReplicatedFirst once, before the rest, and runs its scripts while the client still loads", function(own)
		local place = boot(own, {
			["first/loading.client.luau"] = [[
				local storage = game:GetService("ReplicatedStorage")
				script:SetAttribute("Loaded", game:IsLoaded())
				script:SetAttribute("Storage", #storage:GetChildren())
				script:SetAttribute("Player", game:GetService("Players").LocalPlayer.Name)
				game.Loaded:Wait()
				script:SetAttribute("After", #storage:GetChildren())
			]],
			["shared/Common.luau"] = "return 1",
		})
		local first = place.client("client-1").engine.service "ReplicatedFirst"
		local source = find(first, "loading")
		expect({
			source:GetAttribute "Loaded",
			source:GetAttribute "Storage",
			source:GetAttribute "Player",
			source:GetAttribute "After",
		}):toEqual { false, 0, "Ada", 1 }
		make(place.server, "Folder", nil, place.server.engine.service "ReplicatedFirst")
		place.sleep(0.1)
		expect(#first:GetChildren()):toBe(1)
	end)

	it("replicates a server interface only to its owner, and leaderboard values to everyone", function(own)
		local place = boot(own, {})
		local ada, bo = place.client "client-1", place.client "client-2"
		make(place.server, "ScreenGui", "FromServer", find(ada.serverPlayer, "PlayerGui"))
		make(place.server, "Folder", "leaderstats", ada.serverPlayer)
		place.sleep(0.05)
		assert(
			find(ada.playerGui, "FromServer").ClassName == "ScreenGui"
				and #bo.playerGui:GetChildren() == 0
				and find(bo.engine.service "Players", "Ada.leaderstats").ClassName == "Folder"
				and find(bo.engine.service "Players", "Ada"):FindFirstChild "PlayerGui" == nil
		)
	end)

	it("carries state that the simulated engine keeps beside properties", function(own)
		local place = boot(own, {})
		local server, ada = place.server, place.client "client-1"
		local types = server.engine.datatypes
		local terrain = assert(ws(server):FindFirstChildOfClass "Terrain")
		call(server, terrain, "FillBlock", cf(server, 0), types.Vector3.new(8, 8, 8), types.Enum.Material.Grass)
		call(server, server.engine.service "PhysicsService", "RegisterCollisionGroup", "Ghosts")
		place.sleep(0.05)
		local world = ws(ada)
		assert(call(ada, world, "Raycast", types.Vector3.new(0, 20, 0), types.Vector3.new(0, -40, 0)) ~= nil)
		expect((call(ada, ada.engine.service "PhysicsService", "IsCollisionGroupRegistered", "Ghosts"))):toBe(true)
		call(server, make(server, "Model", "Scaled", ws(server)), "ScaleTo", 2)
		place.sleep(0.05)
		local sound = make(server, "Sound", "Bell", ws(server))
		place.sleep(0.05)
		call(server, sound, "Play")
		place.sleep(0.05)
		expect(find(world, "Bell").IsPlaying):toBe(true)
		call(server, sound, "Stop")
		place.sleep(0.05)
		assert(find(world, "Bell").IsPlaying == false and call(ada, find(world, "Scaled"), "GetScale") == 2)
	end)

	it("restyles a client after a style change on the server, also when memory was collected before", function(own)
		local place = boot(own, {})
		local ada, server = place.client "client-1", place.server
		local storage = rs(server)
		local sheet, base = make(server, "StyleSheet", "Sheet", storage), make(server, "StyleSheet", "Base", storage)
		local rule = make(server, "StyleRule", "Rule", base)
		rule.Selector = "Frame"
		call(server, rule, "SetProperty", "BackgroundTransparency", 0.25)
		call(server, sheet, "SetDerives", { base })
		place.sleep(0.05)
		local screen = make(ada, "ScreenGui", nil, ada.playerGui)
		local frame, link = make(ada, "Frame", nil, screen), make(ada, "StyleLink", nil, screen)
		local shared = rs(ada)
		link.StyleSheet = find(shared, "Base")
		expect((call(ada, find(shared, "Sheet"), "GetDerives"))):toEqual { find(shared, "Base") }
		local styled = assert(ada.bridge.ui, "the fixture has interface fakes").styled
		expect(styled(frame, "BackgroundTransparency")):toBe(0.25)
		for _ = 1, 400 do
			table.create(100_000, 0)
		end
		call(server, rule, "SetProperty", "BackgroundTransparency", 0.75)
		place.sleep(0.05)
		expect(styled(frame, "BackgroundTransparency")):toBe(0.75)
	end)
end)

describe("limits of what a removal takes along", function()
	it("keeps an instance that left a container before the container went", function(own)
		local place = boot(own, {})
		local world, storage = ws(place.server), place.server.engine.service "ServerStorage"
		for _, fate in { "destroyed", "stored" } do
			local box = make(place.server, "Folder", "Box" .. fate, world)
			local inner = make(place.server, "Folder", "Inner" .. fate, box)
			local lid = make(place.server, "Folder", "Lid" .. fate, inner)
			place.step()
			place.server.run(function()
				box.Parent, lid.Parent = rs(place.server), world
				if fate == "destroyed" then
					box:Destroy()
				else
					box.Parent = storage
				end
			end)
			place.sleep(0.1)
			for _, actor in { "client-1", "client-2" } do
				local seen = ws(place.client(actor))
				assert(seen:FindFirstChild("Lid" .. fate) ~= nil and seen:FindFirstChild("Box" .. fate) == nil)
			end
		end
	end)

	it("sends nothing to a player who left", function()
		local engine = Lute.fixture.bridge(nil).placeEngine()
		local tracker = Replication.track {
			engine = engine,
			sources = {},
			refuse = function(message: string): never
				error(message)
			end,
		}
		local player, sent = engine.newInstance("Player", true), 0
		tracker.attach {
			player = player,
			loaded = true,
			send = function()
				sent += 1
			end,
		}
		engine.service("Workspace"):SetAttribute("Step", 1)
		tracker.flush()
		expect(sent):toBe(1)
		tracker.detach(player)
		engine.service("Workspace"):SetAttribute("Step", 2)
		tracker.flush()
		expect(sent):toBe(1)
		tracker.close()
	end)
end)

return nil
