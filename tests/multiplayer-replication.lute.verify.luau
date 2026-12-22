--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Replication = require "../src/roblox/multiplayer-replication"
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

local function raises(actor: Actor, body: () -> ()): string
	local ok, failure = pcall(function(): nil
		actor.run(body)
		return nil
	end)
	expect(ok):toBe(false)
	return tostring(failure)
end

local function x(part: Instance): number
	local position = part.Position
	return assert(tonumber((string.match(tostring(position), "^[^,]+"))))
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
		expect(again):toBe(copy)
		folder:Destroy()
		place.sleep(0.05)
		expect(ada.engine.environment.isAlive(again)):toBe(false)
		expect(environment.isAlive(model)):toBe(false)
	end)

	it("clears what the server cleared before the client finished loading", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.2 } })
		local engine = place.server.engine
		local first, storage = engine.service "ReplicatedFirst", engine.service "ReplicatedStorage"
		local note = engine.newInstance "StringValue"
		note.Name, note.Value = "Note", "early"
		note:SetAttribute("Early", 1)
		note:AddTag "Early"
		note.Parent = first
		place.join { name = "Cy", userId = 3 }
		place.sleep(0.3)
		local cy = place.client "client-3"
		expect(find(cy.engine.service "ReplicatedFirst", "Note"):GetAttribute "Early"):toBe(1)
		expect(cy.stage()):toBe "player"
		note:SetAttribute("Early", nil)
		note:RemoveTag "Early"
		note.Value = ""
		note.Parent = storage
		place.settle()
		local copy = find(cy.engine.service "ReplicatedStorage", "Note")
		expect({ copy:GetAttribute "Early", copy:HasTag "Early", copy.Value }):toEqual { nil, false, "" }
	end)

	it("applies the rest of a frame after one change that it refuses", function(own)
		local place = boot(own, {})
		local engine = place.server.engine
		local image, value = engine.newInstance "ImageLabel", engine.newInstance "IntValue"
		image.Name, value.Name = "Image", "Later"
		image.Parent, value.Parent = engine.service "ReplicatedStorage", engine.service "ReplicatedStorage"
		place.sleep(0.05)
		image.ImageContent = engine.datatypes.Content.fromObject(engine.newInstance "Folder")
		value.Value = 4
		expect(raises(place.server, function()
			engine.environment.scheduler.wait()
		end)):toContain "server: unsupported_replication: ReplicatedStorage.Image.ImageContent holds Content backed by an object"
		place.sleep(0.05)
		for _, client in place.clients() do
			expect(find(client.engine.service "ReplicatedStorage", "Later").Value):toBe(4)
		end
	end)

	it("returns the same instance to a client when it comes back from the server storage", function(own)
		local place = boot(own, {})
		local engine = place.server.engine
		local crate, lid = engine.newInstance "Model", engine.newInstance "Part"
		crate.Name, lid.Name, lid.Parent = "Crate", "Lid", crate
		crate.Parent = workspaceOf(place.server)
		place.sleep(0.05)
		local ada = place.client "client-1"
		local copy = find(workspaceOf(ada), "Crate")
		crate.Parent = engine.service "ServerStorage"
		place.sleep(0.05)
		expect(copy.Parent):toBe(nil)
		lid.Name = "Top"
		crate:SetAttribute("Seen", true)
		crate.Parent = workspaceOf(place.server)
		place.sleep(0.05)
		expect(find(workspaceOf(ada), "Crate")):toBe(copy)
		expect(copy:GetAttribute "Seen"):toBe(true)
		expect(#copy:GetChildren()):toBe(1)
		expect(find(copy, "Top").ClassName):toBe "Part"
	end)

	it("keeps an instance that moves under a parent which entered later in the same frame", function(own)
		local place = boot(own, {})
		local engine = place.server.engine
		local lid, crate = engine.newInstance "Part", engine.newInstance "Model"
		lid.Name, crate.Name = "Lid", "Crate"
		place.server.run(function()
			lid.Parent = workspaceOf(place.server)
			crate.Parent = workspaceOf(place.server)
			lid.Parent = crate
		end)
		place.sleep(0.05)
		place.join { name = "Cy", userId = 3 }
		place.settle()
		for _, client in place.clients() do
			expect(find(workspaceOf(client), "Crate.Lid").ClassName):toBe "Part"
			expect(workspaceOf(client):FindFirstChild "Lid"):toBe(nil)
		end
		place.server.run(function()
			local box = engine.newInstance "Model"
			box.Name = "Box"
			lid.Parent = workspaceOf(place.server)
			crate:Destroy()
			box.Parent = workspaceOf(place.server)
			lid.Parent = box
		end)
		place.sleep(0.05)
		for _, client in place.clients() do
			expect(find(workspaceOf(client), "Box.Lid").ClassName):toBe "Part"
			expect(workspaceOf(client):FindFirstChild "Crate"):toBe(nil)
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
		expect(find(ada.playerGui, "HudAda.Score").ClassName):toBe "TextLabel"
		expect(find(bo.playerGui, "HudBo.Score").ClassName):toBe "TextLabel"
		expect(ada.playerGui:FindFirstChild "HudBo"):toBe(nil)
		expect(ada.serverPlayer:FindFirstChild("HudAda", true) ~= nil):toBe(true)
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

	it("restyles a client after a style change on the server, also when memory was collected before", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		local server = place.server.engine
		local storage = server.service "ReplicatedStorage"
		local function made(class: string, name: string, parent: Instance): Instance
			local object = server.newInstance(class)
			object.Name, object.Parent = name, parent
			return object
		end
		local sheet, base = made("StyleSheet", "Sheet", storage), made("StyleSheet", "Base", storage)
		local rule = made("StyleRule", "Rule", base)
		rule.Selector = "Frame"
		local function style(value: number)
			server.environment.method(rule, "SetProperty")(rule, "BackgroundTransparency", value)
		end
		style(0.25)
		server.environment.method(sheet, "SetDerives")(sheet, { base })
		place.sleep(0.05)
		local screen, frame = ada.engine.newInstance "ScreenGui", ada.engine.newInstance "Frame"
		local link = ada.engine.newInstance "StyleLink"
		link.StyleSheet = find(ada.engine.service "ReplicatedStorage", "Base")
		link.Parent, frame.Parent, screen.Parent = screen, screen, ada.playerGui
		local shared = ada.engine.service "ReplicatedStorage"
		local derives = ada.engine.environment.method(find(shared, "Sheet"), "GetDerives")
		expect(derives(find(shared, "Sheet"))):toEqual { find(shared, "Base") }
		local styled = assert(ada.bridge.ui, "the fixture has interface fakes").styled
		expect(styled(frame, "BackgroundTransparency")):toBe(0.25)
		for _ = 1, 400 do
			table.create(100_000, 0)
		end
		style(0.75)
		place.sleep(0.05)
		expect(styled(frame, "BackgroundTransparency")):toBe(0.75)
	end)
end)

describe("limits of what a removal takes along", function()
	it("keeps an instance that left a container before the container went", function(own)
		local place = boot(own, {})
		local server = place.server.engine
		local world, storage = server.service "Workspace", server.service "ServerStorage"
		for _, fate in { "destroyed", "stored" } do
			local box, inner, lid =
				server.newInstance "Folder", server.newInstance "Folder", server.newInstance "Folder"
			box.Name, inner.Name, lid.Name = "Box" .. fate, "Inner" .. fate, "Lid" .. fate
			lid.Parent, inner.Parent, box.Parent = inner, box, world
			place.step()
			place.server.run(function()
				box.Parent = server.service "ReplicatedStorage"
				lid.Parent = world
				if fate == "destroyed" then
					box:Destroy()
				else
					box.Parent = storage
				end
			end)
			place.sleep(0.1)
			for _, actor in { "client-1", "client-2" } do
				local seen = place.client(actor).engine.service "Workspace"
				expect(seen:FindFirstChild("Lid" .. fate) ~= nil):toBe(true)
				expect(seen:FindFirstChild("Box" .. fate)):toBe(nil)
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
		local player = engine.newInstance("Player", true)
		local sent = 0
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

	it("lets a teleport by the server win over a player who walks in every frame", function(own)
		for _, delay in { 0, 0.07 } do
			local place = boot(own, {}, { network = { delaySeconds = delay } })
			local ada, bo = place.client "client-1", place.client "client-2"
			local frames = ada.engine.datatypes.CFrame
			ada.engine.environment.scheduler.spawn(function()
				local root = find(character(ada, "Ada"), "HumanoidRootPart")
				while true do
					root.CFrame = frames.new(x(root) + 0.5, 0, 0)
					ada.engine.environment.scheduler.wait()
				end
			end)
			place.sleep(1)
			local model = character(place.server, "Ada")
			local before = x(find(model, "HumanoidRootPart"))
			expect(before):toBeGreaterThan(10)
			place.server.run(function()
				place.server.engine.environment.method(model, "PivotTo")(
					model,
					place.server.engine.datatypes.CFrame.new(1000, 0, 0)
				)
			end)
			place.sleep(2)
			expect(x(find(model, "HumanoidRootPart"))):toBeGreaterThan(1000 + 30)
			place.server.engine.environment.connect(place.server.engine.service("RunService").Heartbeat, function()
				if x(find(model, "HumanoidRootPart")) < 5000 then
					find(model, "HumanoidRootPart").CFrame = place.server.engine.datatypes.CFrame.new(5000, 0, 0)
				end
			end)
			place.sleep(2)
			local reached = x(find(model, "HumanoidRootPart"))
			expect(reached):toBeGreaterThan(5000 + 30)
			for _, client in { ada, bo } do
				local seen = x(find(character(client, "Ada"), "HumanoidRootPart"))
				expect(math.abs(seen - reached) < 10):toBe(true)
			end
		end
	end)

	it("settles on the last owner's position when a push and a server write cross", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.05 } })
		local ada, bo = place.client "client-1", place.client "client-2"
		local root = find(character(place.server, "Ada"), "HumanoidRootPart")
		local copy = find(character(ada, "Ada"), "HumanoidRootPart")
		root.CFrame = place.server.engine.datatypes.CFrame.new(500, 0, 0)
		copy.CFrame = ada.engine.datatypes.CFrame.new(3, 0, 0)
		place.sleep(0.5)
		expect(x(root)):toBe(500)
		expect(x(copy)):toBe(500)
		copy.CFrame = ada.engine.datatypes.CFrame.new(4, 0, 0)
		place.sleep(0.5)
		for _, actor in { place.server, ada, bo } do
			expect(x(find(character(actor, "Ada"), "HumanoidRootPart"))):toBe(4)
		end
	end)

	it("sends the position of an anchored part only from the server", function(own)
		local place = boot(own, {})
		local ada, bo = place.client "client-1", place.client "client-2"
		local slab = place.server.engine.newInstance "Part"
		slab.Name, slab.Anchored = "Slab", true
		slab.Parent = workspaceOf(place.server)
		place.sleep(0.05)
		ada.run(function()
			find(workspaceOf(ada), "Slab").CFrame = ada.engine.datatypes.CFrame.new(9, 0, 0)
		end)
		place.sleep(0.05)
		expect(x(slab)):toBe(0)
		expect(x(find(workspaceOf(bo), "Slab"))):toBe(0)
		slab.CFrame = place.server.engine.datatypes.CFrame.new(2, 0, 0)
		place.sleep(0.05)
		expect(x(find(workspaceOf(ada), "Slab"))):toBe(2)
	end)

	it("corrects a client whose part got another owner while its push was under way", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.05 } })
		local ada = place.client "client-1"
		local cart = place.server.engine.newInstance "Part"
		cart.Name = "Cart"
		cart.Parent = workspaceOf(place.server)
		local setOwner = place.server.engine.environment.method(cart, "SetNetworkOwner")
		setOwner(cart, ada.serverPlayer)
		place.sleep(0.2)
		local copy = find(workspaceOf(ada), "Cart")
		copy.CFrame = ada.engine.datatypes.CFrame.new(9, 0, 0)
		place.step()
		setOwner(cart, nil)
		place.sleep(0.3)
		expect(x(cart)):toBe(0)
		expect(x(copy)):toBe(0)
	end)

	it("keeps every side equal when the server moves a part out and back while a push is under way", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.05 } })
		local ada, bo = place.client "client-1", place.client "client-2"
		local cart = place.server.engine.newInstance "Part"
		cart.Name, cart.Parent = "Cart", workspaceOf(place.server)
		place.server.engine.environment.method(cart, "SetNetworkOwner")(cart, ada.serverPlayer)
		place.sleep(0.2)
		find(workspaceOf(ada), "Cart").CFrame = ada.engine.datatypes.CFrame.new(9, 0, 0)
		place.step()
		cart.Parent = place.server.engine.service "ServerStorage"
		cart.Parent = workspaceOf(place.server)
		place.sleep(0.3)
		expect(x(cart)):toBe(0)
		for _, client in { ada, bo } do
			expect(x(find(workspaceOf(client), "Cart"))):toBe(0)
		end
	end)

	it("lets a client keep moving a character that the server already replaced", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.1 } })
		local ada = place.client "client-1"
		local old = find(character(ada, "Ada"), "HumanoidRootPart")
		place.respawn "client-1"
		ada.run(function()
			old.CFrame = ada.engine.datatypes.CFrame.new(9, 0, 0)
		end)
		place.settle()
		local fresh = find(character(ada, "Ada"), "HumanoidRootPart")
		expect(fresh == old):toBe(false)
		expect(x(find(character(place.server, "Ada"), "HumanoidRootPart")) == 9):toBe(false)
	end)

	it("forgets the owner of a part when that player leaves", function(own)
		local place = boot(own, {})
		local bo = place.client "client-2"
		local cart = place.server.engine.newInstance "Part"
		cart.Parent = workspaceOf(place.server)
		local environment = place.server.engine.environment
		environment.method(cart, "SetNetworkOwner")(cart, bo.serverPlayer)
		place.disconnect "client-2"
		local ok, failure = pcall(environment.method(cart, "GetNetworkOwner"), cart)
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain "unsupported_replication: the automatic network owner"
		place.rejoin "client-2"
		place.settle()
		expect((pcall(environment.method(cart, "GetNetworkOwner"), cart))):toBe(false)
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
		end)):toContain "whose network owner is automatic"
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
		end)):toContain "destroyed Workspace.Ada.Head"
		expect(raises(ada, function()
			find(character(ada, "Ada"), "Humanoid").Health = 0
		end)):toContain "set the health of its own character"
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
