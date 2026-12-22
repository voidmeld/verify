--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

type Instance = Roblox.Instance
type Actor = Roblox.MultiplayerPlaceActor

local function find(root: Instance, path: string): Instance
	local current = root
	for name in string.gmatch(path, "[^%.]+") do
		current = assert(current:FindFirstChild(name), "missing " .. name .. " in " .. current:GetFullName())
	end
	return current
end

local function workspaceOf(actor: Actor): Instance
	return actor.engine.service "Workspace"
end

local function refusal(place: Roblox.MultiplayerPlace): string
	local ok, failure = pcall(function(): nil
		place.step()
		return nil
	end)
	expect(ok):toBe(false)
	return tostring(failure)
end

local function raises(actor: Actor, body: () -> ()): boolean
	local ok = pcall(function(): nil
		actor.run(body)
		return nil
	end)
	return not ok
end

local function character(actor: Actor, name: string): Instance
	return find(workspaceOf(actor), name)
end

describe("server state in a multiplayer place", function()
	it("replicates creation, properties, attributes, tags, references, moves and removal", function(own)
		local place = boot(own, {})
		local server, ada = place.server, place.client "client-1"
		local environment = server.engine.environment
		local types = server.engine.datatypes
		local model = server.engine.newInstance "Model"
		model.Name = "Crate"
		local part = server.engine.newInstance "Part"
		part.Name, part.Anchored = "Lid", true
		part.CFrame = types.CFrame.new(1, 2, 3)
		part:SetAttribute("Weight", 4)
		part:AddTag "Heavy"
		part.Parent = model
		model.PrimaryPart = part
		model.Parent = workspaceOf(server)
		local pointer = server.engine.newInstance "ObjectValue"
		pointer.Name = "Pointer"
		pointer.Value = part
		pointer.Parent = server.engine.service "ReplicatedStorage"
		expect(workspaceOf(ada):FindFirstChild "Crate"):toBe(nil)
		place.step()
		place.step()
		local copy = find(workspaceOf(ada), "Crate")
		local lid = find(copy, "Lid")
		expect(copy == model):toBe(false)
		expect(copy.PrimaryPart):toBe(lid)
		expect(lid.CFrame):toBe(types.CFrame.new(1, 2, 3))
		expect({ lid:GetAttribute "Weight", lid:HasTag "Heavy", lid.Anchored }):toEqual { 4, true, true }
		expect(find(ada.engine.service "ReplicatedStorage", "Pointer").Value):toBe(lid)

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
		expect({ lid:HasTag "Heavy", lid:GetAttribute "Weight" }):toEqual { false, nil }
		expect(find(ada.engine.service "ReplicatedStorage", "Pointer").Value):toBe(nil)

		local folder = server.engine.newInstance "Folder"
		folder.Name = "Shelf"
		folder.Parent = workspaceOf(server)
		model.Parent = folder
		place.sleep(0.05)
		expect(find(workspaceOf(ada), "Shelf.Crate")):toBe(copy)

		model.Parent = server.engine.service "ServerStorage"
		place.sleep(0.05)
		expect(copy.Parent):toBe(nil)
		expect(ada.engine.environment.isAlive(copy)):toBe(true)
		model.Parent = folder
		place.sleep(0.05)
		local again = find(workspaceOf(ada), "Shelf.Crate")
		expect(again == copy):toBe(false)
		folder:Destroy()
		place.sleep(0.05)
		expect(ada.engine.environment.isAlive(again)):toBe(false)
		expect(environment.isAlive(model)):toBe(false)
	end)

	it("keeps following instances that the project mounted before any client joined", function(own)
		local place = boot(own, { ["shared/Settings.luau"] = "return 1" }, nil, {
			Workspace = {
				["$className"] = "Workspace",
				Lamp = { ["$className"] = "Folder", ["$attributes"] = { Lit = false } },
			},
		})
		find(workspaceOf(place.server), "Lamp"):SetAttribute("Lit", true)
		find(place.server.engine.service "ReplicatedStorage", "Settings"):SetAttribute("Mode", "night")
		place.server.engine.service("Lighting").ClockTime = 3
		place.sleep(0.05)
		for _, client in place.clients() do
			expect(find(workspaceOf(client), "Lamp"):GetAttribute "Lit"):toBe(true)
			expect(find(client.engine.service "ReplicatedStorage", "Settings"):GetAttribute "Mode"):toBe "night"
			expect(client.engine.service("Lighting").ClockTime):toBe(3)
		end
	end)

	it("keeps server containers and server scripts off the clients", function(own)
		local place = boot(own, {
			["server/Logic.server.luau"] = "",
			["storage/Secret.luau"] = "return 1",
			["shared/Common.luau"] = "return 1",
		})
		for _, client in place.clients() do
			expect(#client.engine.service("ServerScriptService"):GetChildren()):toBe(0)
			expect(#client.engine.service("ServerStorage"):GetChildren()):toBe(0)
			expect(#client.engine.service("ReplicatedStorage"):GetChildren()):toBe(1)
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
			local model = place.server.engine.newInstance "Model"
			model.Name = "Crate"
			local part = place.server.engine.newInstance "Part"
			part.Name, part.Parent = "Lid", model
			model.Parent = workspaceOf(place.server)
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
		local ada = place.client "client-1"
		local first = ada.engine.service "ReplicatedFirst"
		local source = find(first, "loading")
		expect({
			source:GetAttribute "Loaded",
			source:GetAttribute "Storage",
			source:GetAttribute "Player",
			source:GetAttribute "After",
		}):toEqual { false, 0, "Ada", 1 }
		local folder = place.server.engine.newInstance "Folder"
		folder.Parent = place.server.engine.service "ReplicatedFirst"
		place.sleep(0.1)
		expect(#first:GetChildren()):toBe(1)
	end)

	it("replicates a server interface only to its owner, and leaderboard values to everyone", function(own)
		local place = boot(own, {})
		local ada, bo = place.client "client-1", place.client "client-2"
		local gui = place.server.engine.newInstance "ScreenGui"
		gui.Name = "FromServer"
		gui.Parent = find(ada.serverPlayer, "PlayerGui")
		local stats = place.server.engine.newInstance "Folder"
		stats.Name = "leaderstats"
		stats.Parent = ada.serverPlayer
		place.sleep(0.05)
		expect(find(ada.playerGui, "FromServer").ClassName):toBe "ScreenGui"
		expect(#bo.playerGui:GetChildren()):toBe(0)
		expect(find(bo.engine.service "Players", "Ada.leaderstats").ClassName):toBe "Folder"
		expect(find(bo.engine.service "Players", "Ada"):FindFirstChild "PlayerGui"):toBe(nil)
	end)

	it("carries state that the simulated engine keeps beside properties", function(own)
		local place = boot(own, {})
		local server, ada = place.server, place.client "client-1"
		local types = server.engine.datatypes
		local environment = server.engine.environment
		local terrain = assert(workspaceOf(server):FindFirstChildOfClass "Terrain")
		environment.method(terrain, "FillBlock")(
			terrain,
			types.CFrame.new(0, 0, 0),
			types.Vector3.new(8, 8, 8),
			types.Enum.Material.Grass
		)
		local physics = server.engine.service "PhysicsService"
		environment.method(physics, "RegisterCollisionGroup")(physics, "Ghosts")
		place.sleep(0.05)
		local world = workspaceOf(ada)
		local hit = ada.engine.environment.method(world, "Raycast")(
			world,
			types.Vector3.new(0, 20, 0),
			types.Vector3.new(0, -40, 0)
		)
		expect(hit == nil):toBe(false)
		local copied = ada.engine.service "PhysicsService"
		expect((ada.engine.environment.method(copied, "IsCollisionGroupRegistered")(copied, "Ghosts"))):toBe(true)
		local model = server.engine.newInstance "Model"
		model.Name = "Scaled"
		model.Parent = workspaceOf(server)
		environment.method(model, "ScaleTo")(model, 2)
		place.sleep(0.05)
		local sound = server.engine.newInstance "Sound"
		sound.Name = "Bell"
		sound.Parent = workspaceOf(server)
		place.sleep(0.05)
		environment.method(sound, "Play")(sound)
		place.sleep(0.05)
		expect(find(world, "Bell").IsPlaying):toBe(true)
		environment.method(sound, "Stop")(sound)
		place.sleep(0.05)
		expect(find(world, "Bell").IsPlaying):toBe(false)
		local scaled = find(world, "Scaled")
		expect((ada.engine.environment.method(scaled, "GetScale")(scaled))):toBe(2)
	end)
end)

describe("client physics in a multiplayer place", function()
	it("moves a character from its owner to the server and the other clients, and from nobody else", function(own)
		local place = boot(own, {})
		local ada, bo = place.client "client-1", place.client "client-2"
		local types = ada.engine.datatypes
		local target = types.CFrame.new(10, 5, 0)
		ada.run(function()
			find(character(ada, "Ada"), "HumanoidRootPart").CFrame = target
		end)
		place.sleep(0.1)
		expect(find(character(place.server, "Ada"), "HumanoidRootPart").CFrame):toBe(target)
		expect(find(character(bo, "Ada"), "HumanoidRootPart").CFrame):toBe(target)
		bo.run(function()
			find(character(bo, "Ada"), "HumanoidRootPart").CFrame = types.CFrame.new(-1, 0, 0)
		end)
		place.sleep(0.1)
		expect(find(character(place.server, "Ada"), "HumanoidRootPart").CFrame):toBe(target)
		expect(find(character(ada, "Ada"), "HumanoidRootPart").CFrame):toBe(target)
	end)

	it("follows SetNetworkOwner over a joined assembly and refuses automatic ownership", function(own)
		local place = boot(own, {})
		local server, ada = place.server, place.client "client-1"
		local environment = server.engine.environment
		local types = server.engine.datatypes
		local function part(name: string): Instance
			local made = server.engine.newInstance "Part"
			made.Name = name
			made.Parent = workspaceOf(server)
			return made
		end
		local cart, wheel, loose = part "Cart", part "Wheel", part "Loose"
		local weld = server.engine.newInstance "WeldConstraint"
		weld.Part0, weld.Part1 = cart, wheel
		weld.Parent = cart
		environment.method(cart, "SetNetworkOwner")(cart, ada.serverPlayer)
		expect((environment.method(wheel, "GetNetworkOwner")(wheel))):toBe(ada.serverPlayer)
		place.sleep(0.05)
		ada.run(function()
			find(workspaceOf(ada), "Wheel").CFrame = types.CFrame.new(3, 0, 0)
		end)
		place.sleep(0.05)
		expect(wheel.CFrame):toBe(types.CFrame.new(3, 0, 0))
		environment.method(cart, "SetNetworkOwner")(cart, nil)
		ada.run(function()
			find(workspaceOf(ada), "Wheel").CFrame = types.CFrame.new(9, 0, 0)
		end)
		place.sleep(0.05)
		expect(wheel.CFrame):toBe(types.CFrame.new(3, 0, 0))

		local ok, failure = pcall(environment.method(loose, "GetNetworkOwner"), loose)
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain "unsupported_replication: the automatic network owner"
		expect(raises(ada, function()
			find(workspaceOf(ada), "Loose").CFrame = types.CFrame.new(1, 0, 0)
		end)):toBe(true)
		expect(refusal(place)):toContain "whose network owner is automatic"
		loose.Anchored = true
		local anchored, reason = pcall(environment.method(loose, "SetNetworkOwner"), loose, nil)
		expect(anchored):toBe(false)
		expect(tostring(reason)):toContain "cannot be called on Anchored parts"
		local onClient = find(workspaceOf(ada), "Cart")
		local refused, why = pcall(ada.engine.environment.method(onClient, "SetNetworkOwner"), onClient, nil)
		expect(refused):toBe(false)
		expect(tostring(why)):toContain "can only be called from the Server"
	end)

	it("refuses client changes to its own character that the engine may replicate", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		expect(raises(ada, function()
			find(character(ada, "Ada"), "Head"):Destroy()
		end)):toBe(true)
		expect(refusal(place)):toContain "destroyed DataModel.Workspace.Ada.Head"
		expect(raises(ada, function()
			find(character(ada, "Ada"), "Humanoid").Health = 0
		end)):toBe(true)
		expect(refusal(place)):toContain "set the health of its own character"
		place.step()
	end)
end)

describe("limits of a multiplayer place", function()
	it("refuses instance streaming until the caller accepts full replication", function(own)
		local tree = {
			Workspace = { ["$className"] = "Workspace", ["$properties"] = { StreamingEnabled = true } },
		}
		local ok, failure = pcall(function(): unknown
			return boot(own, {}, nil, tree)
		end)
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain "streaming is not modelled"
		local place = boot(own, {}, { streaming = "everything" }, tree)
		expect(#place.clients()):toBe(2)
	end)

	it("raises for engine features that would cross clients and have no model", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		local environment = ada.engine.environment
		local channel = find(ada.engine.service "TextChatService", "TextChannels.RBXGeneral")
		local prompt = ada.engine.newInstance "ProximityPrompt"
		local humanoid = find(character(ada, "Ada"), "Humanoid")
		for _, call in
			{
				{ object = channel, method = "SendAsync" },
				{ object = prompt, method = "InputHoldBegin" },
				{ object = humanoid, method = "EquipTool" },
			}
		do
			local ok, failure = pcall(environment.method(call.object, call.method), call.object)
			expect(ok):toBe(false)
			expect(tostring(failure)):toContain "unsupported_method"
		end
	end)

	it("raises for server services that a client calls", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		local calls: { [string]: string } = {
			DataStoreService = "GetDataStore",
			MemoryStoreService = "GetHashMap",
			MessagingService = "PublishAsync",
		}
		for service, method in calls do
			local object = ada.engine.service(service)
			local ok, failure = pcall(ada.engine.environment.method(object, method), object, "name")
			expect(ok):toBe(false)
			expect(tostring(failure)):toContain "can only be called from the server"
		end
	end)
end)

return nil
