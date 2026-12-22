--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

type Client = Roblox.MultiplayerPlaceClient

local function find(root: Roblox.Instance, path: string): Roblox.Instance
	local current = root
	for name in string.gmatch(path, "[^%.]+") do
		current = assert(current:FindFirstChild(name), "missing " .. name .. " in " .. current:GetFullName())
	end
	return current
end

local function pair(place: Roblox.MultiplayerPlace): (Client, Client)
	return place.client "client-1", place.client "client-2"
end

describe("clients of one multiplayer place stay isolated", function()
	it("gives each client its own LocalPlayer, PlayerGui, PlayerScripts and script instances", function(own)
		local place = boot(own, {
			["client/hud.client.luau"] = [[
				local player = game:GetService("Players").LocalPlayer
				local gui = Instance.new("ScreenGui")
				gui.Name = "Hud"
				gui.ResetOnSpawn = false
				gui:SetAttribute("Owner", player.Name)
				gui:SetAttribute("Script", script:GetFullName())
				gui.Parent = player:WaitForChild("PlayerGui")
			]],
		})
		local ada, bo = pair(place)
		expect(ada.engine.service("Players").LocalPlayer):toBe(ada.player)
		expect(bo.engine.service("Players").LocalPlayer):toBe(bo.player)
		expect(place.server.engine.service("Players").LocalPlayer):toBe(nil)
		expect({ ada.player.Name, bo.player.Name }):toEqual { "Ada", "Bo" }
		local first, second = find(ada.playerGui, "Hud"), find(bo.playerGui, "Hud")
		expect(first == second):toBe(false)
		expect({ first:GetAttribute "Owner", second:GetAttribute "Owner" }):toEqual { "Ada", "Bo" }
		expect({ first:GetAttribute "Script", second:GetAttribute "Script" }):toEqual {
			"DataModel.Players.Ada.PlayerScripts.hud",
			"DataModel.Players.Bo.PlayerScripts.hud",
		}
		expect(#ada.playerGui:GetChildren()):toBe(1)
		expect(#find(ada.serverPlayer, "PlayerGui"):GetChildren()):toBe(0)
		local other = find(ada.engine.service "Players", "Bo")
		expect(other:FindFirstChild "PlayerGui"):toBe(nil)
		expect(other:FindFirstChild "PlayerScripts"):toBe(nil)
		expect(ada.serverPlayer:FindFirstChild "PlayerScripts"):toBe(nil)
	end)

	it("gives each client its own module cache and globals", function(own)
		local source = [[
			local State = require(game:GetService("ReplicatedStorage").State)
			State.count += 1
			State.owner = game:GetService("Players").LocalPlayer.Name
			_G.owner = State.owner
			shared.owner = State.owner
			local Alias = require("@pkg/alias.luau")
			Alias.count += 1
			script:SetAttribute("Seen", State.count .. State.owner .. _G.owner .. shared.owner .. Alias.count)
		]]
		local place = boot(own, {
			["shared/State.luau"] = "return { count = 0 }",
			["server/Keep.server.luau"] = "require(game:GetService('ReplicatedStorage').State).count += 10",
			["client/one.client.luau"] = source,
			["storage/alias.luau"] = "return { count = 0 }",
		}, { aliases = { pkg = "storage" } })
		local ada, bo = pair(place)
		local function seen(client: Client): unknown
			return find(client.player, "PlayerScripts.one"):GetAttribute "Seen"
		end
		expect({ seen(ada), seen(bo) }):toEqual { "1AdaAdaAda1", "1BoBoBo1" }
	end)

	it("gives each client its own camera, viewport and device profile", function(own)
		local place = boot(own, {
			["client/device.client.luau"] = [[
				local input = game:GetService("UserInputService")
				local gui = game:GetService("GuiService")
				script:SetAttribute("Touch", input.TouchEnabled)
				script:SetAttribute("TenFoot", gui:IsTenFootInterface())
				script:SetAttribute("Width", workspace.CurrentCamera.ViewportSize.X)
				workspace.CurrentCamera.CFrame = CFrame.new(game:GetService("Players").LocalPlayer.UserId * 100, 0, 0)
			]],
		}, {
			clients = {
				{ name = "Ada", userId = 1, device = "phone_portrait" },
				{ name = "Bo", userId = 2, device = "console" },
				{ name = "Cy", userId = 3, viewport = { x = 640, y = 480 } },
			},
		})
		local rows: { { unknown } } = {}
		for _, client in place.clients() do
			local source = find(client.player, "PlayerScripts.device")
			table.insert(rows, {
				source:GetAttribute "Touch",
				source:GetAttribute "TenFoot",
				source:GetAttribute "Width",
			})
			expect(client.engine.service("Workspace").CurrentCamera):toBe(client.camera)
			expect(client.camera.CFrame):toBe(client.engine.datatypes.CFrame.new(client.subject.userId * 100, 0, 0))
		end
		local phone, console = Roblox.deviceProfiles.get "phone_portrait", Roblox.deviceProfiles.get "console"
		expect(phone.width == console.width):toBe(false)
		expect(rows):toEqual { { true, false, phone.width }, { false, true, console.width }, { false, false, 640 } }
		Roblox.deviceProfiles.apply(place.client("client-3").engine, "phone_landscape")
		expect(place.client("client-3").runtime.device().id):toBe "iphone_14"
		expect(place.client("client-2").runtime.device().id):toBe "xbox"
		for _, client in place.clients() do
			local cameras = 0
			for _, child in client.engine.service("Workspace"):GetChildren() do
				cameras += if child.ClassName == "Camera" then 1 else 0
			end
			expect(cameras):toBe(1)
		end
		local serverCamera = place.server.engine.service("Workspace").CurrentCamera
		expect(serverCamera == place.client("client-1").camera):toBe(false)
	end)

	it("gives each client its own input, focus and selection", function(own)
		local place = boot(own, {
			["client/form.client.luau"] = [[
				local input = game:GetService("UserInputService")
				local gui = Instance.new("ScreenGui")
				gui.Name = "Form"
				gui.ResetOnSpawn = false
				local box = Instance.new("TextBox")
				box.Size = UDim2.fromOffset(200, 40)
				box.Position = UDim2.fromOffset(20, 20)
				box.Parent = gui
				local button = Instance.new("TextButton")
				button.Size = UDim2.fromOffset(200, 40)
				button.Position = UDim2.fromOffset(20, 100)
				button.Parent = gui
				button.Activated:Connect(function() gui:SetAttribute("Clicks", (gui:GetAttribute("Clicks") or 0) + 1) end)
				input.InputBegan:Connect(function(object)
					if object.KeyCode ~= Enum.KeyCode.None then
						gui:SetAttribute("Key", object.KeyCode.Name)
					end
				end)
				gui.Parent = game:GetService("Players").LocalPlayer.PlayerGui
			]],
		})
		local ada, bo = pair(place)
		ada.device.key("E", true)
		ada.device.mouse("left", 120, 120, true)
		ada.device.mouse("left", 120, 120, false)
		place.step()
		local first, second = find(ada.playerGui, "Form"), find(bo.playerGui, "Form")
		expect({ first:GetAttribute "Key", first:GetAttribute "Clicks" }):toEqual { "E", 1 }
		expect(second:GetAttribute "Key"):toBe(nil)
		expect(second:GetAttribute "Clicks"):toBe(nil)
		local function held(client: Client): unknown
			local service = client.engine.service "UserInputService"
			return (
				client.engine.environment.method(service, "IsKeyDown")(service, client.engine.datatypes.Enum.KeyCode.E)
			)
		end
		expect({ held(ada), held(bo) }):toEqual { true, false }
		ada.device.mouse("left", 60, 40, true)
		ada.device.mouse("left", 60, 40, false)
		place.step()
		local function focused(client: Client): unknown
			local service = client.engine.service "UserInputService"
			return (client.engine.environment.method(service, "GetFocusedTextBox")(service))
		end
		expect(focused(ada)):toBe(find(first, "TextBox"))
		expect(focused(bo)):toBe(nil)
		bo.engine.service("GuiService").SelectedObject = find(second, "TextButton")
		expect(ada.engine.service("GuiService").SelectedObject):toBe(nil)
	end)

	it("keeps instances and changes that a client makes away from the server and the other clients", function(own)
		local place = boot(own, {
			["server/world.server.luau"] = [[
				local folder = Instance.new("Folder")
				folder.Name = "World"
				folder:SetAttribute("Score", 1)
				local part = Instance.new("Part")
				part.Name = "Door"
				part.Anchored = true
				part.Parent = folder
				folder.Parent = workspace
			]],
		})
		local ada, bo = pair(place)
		ada.run(function()
			local world = find(ada.engine.service "Workspace", "World")
			world:SetAttribute("Score", 99)
			find(world, "Door").Transparency = 1
			world:AddTag "Mine"
			local extra = ada.engine.newInstance "Part"
			extra.Name = "Local"
			extra.Parent = world
		end)
		place.sleep(0.2)
		for _, side in { place.server.engine, bo.engine } do
			local world = find(side.service "Workspace", "World")
			expect(world:GetAttribute "Score"):toBe(1)
			expect(find(world, "Door").Transparency):toBe(0)
			expect(world:HasTag "Mine"):toBe(false)
			expect(world:FindFirstChild "Local"):toBe(nil)
		end
		expect(find(ada.engine.service "Workspace", "World"):GetAttribute "Score"):toBe(99)
		place.server.run(function()
			find(place.server.engine.service "Workspace", "World"):SetAttribute("Score", 2)
		end)
		place.sleep(0.1)
		expect(find(ada.engine.service "Workspace", "World"):GetAttribute "Score"):toBe(2)
	end)

	it("gives each client its own signals, tags, core interface flags and unique values", function(own)
		local place = boot(own, {
			["client/values.client.luau"] = [[
				local collection = game:GetService("CollectionService")
				local tagged = 0
				collection:GetInstanceAddedSignal("Marked"):Connect(function() tagged += 1 script:SetAttribute("Tagged", tagged) end)
				game:GetService("StarterGui"):SetCoreGuiEnabled(Enum.CoreGuiType.Backpack, game:GetService("Players").LocalPlayer.Name == "Ada")
				script:SetAttribute("Guid", game:GetService("HttpService"):GenerateGUID(false))
				script:SetAttribute("Random", math.random())
				script:SetAttribute("Fresh", Random.new():NextNumber())
				script:SetAttribute("Clock", os.clock())
			]],
		})
		local ada, bo = pair(place)
		local first = find(ada.player, "PlayerScripts.values")
		local second = find(bo.player, "PlayerScripts.values")
		for _, name in { "Guid", "Random", "Fresh", "Clock" } do
			expect(first:GetAttribute(name) == second:GetAttribute(name)):toBe(false)
		end
		ada.run(function()
			local folder = ada.engine.newInstance "Folder"
			folder.Parent = ada.engine.service "Workspace"
			folder:AddTag "Marked"
		end)
		expect({ first:GetAttribute "Tagged", second:GetAttribute "Tagged" }):toEqual { 1, nil }
		local function backpack(client: Client): unknown
			local starter = client.engine.service "StarterGui"
			return (
				client.engine.environment.method(starter, "GetCoreGuiEnabled")(
					starter,
					client.engine.datatypes.Enum.CoreGuiType.Backpack
				)
			)
		end
		expect({ backpack(ada), backpack(bo) }):toEqual { true, false }
	end)

	it("refuses to use an instance of one client inside another", function(own)
		local place = boot(own, {})
		local ada, bo = pair(place)
		local part = ada.engine.newInstance "Folder"
		local ok, failure = pcall(function()
			part.Parent = bo.engine.service "Workspace"
		end)
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain "belong to this environment"
	end)
end)

return nil
