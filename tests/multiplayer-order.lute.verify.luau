--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"
local taskOrder = require "./fixtures/task-order"

type Place = Roblox.MultiplayerPlace

local WATCHER = [[
	local storage = game:GetService("ReplicatedStorage")
	local event = storage:WaitForChild("Event")
	local function watch(object)
		object.AttributeChanged:Connect(function(name)
			print(object.Name, name, object:GetAttribute(name))
		end)
	end
	workspace.ChildAdded:Connect(function(object)
		if object:IsA("Folder") then
			print("added", object.Name, object:GetAttribute("Kind"))
			watch(object)
		end
	end)
	workspace.ChildRemoved:Connect(function(object)
		if object:IsA("Folder") then
			print("removed", object.Name)
		end
	end)
	event.OnClientEvent:Connect(function(label, object)
		print("event", label, object and object.Name, object and object:GetAttribute("Kind"), object and object.Parent)
	end)
]]
local SERVER = [[
	local event = Instance.new("RemoteEvent")
	event.Name = "Event"
	event.Parent = game:GetService("ReplicatedStorage")
]]

local function printed(place: Place, actor: string): { string }
	local lines: { string } = {}
	for _, entry in place.diagnostics() do
		if entry.actor == actor and entry.kind == "print" then
			table.insert(lines, entry.text)
		end
	end
	return lines
end

local function watched(own: (() -> ...unknown) -> ()): (Place, (label: string, object: unknown) -> (), () -> { string })
	local place = boot(own, { ["server/a.server.luau"] = SERVER, ["client/b.client.luau"] = WATCHER })
	local server = place.server.engine
	local event = assert(server.service("ReplicatedStorage"):FindFirstChild "Event")
	local seen = 0
	return place,
		function(label: string, object: unknown)
			server.environment.method(event, "FireAllClients")(event, label, object)
		end,
		function(): { string }
			place.sleep(0.1)
			local lines = printed(place, "client-1")
			expect(printed(place, "client-2")):toEqual(lines)
			local fresh = table.move(lines, seen + 1, #lines, 1, {})
			seen = #lines
			return fresh
		end
end

describe("the order of one frame in a multiplayer place", function()
	it("resumes tasks in the measured engine order on the server and on every client", function(own)
		local check = "print('checked', (function() " .. taskOrder .. " end)())"
		local place = boot(own, { ["server/a.server.luau"] = check, ["client/b.client.luau"] = check })
		place.sleep(12)
		expect(place.lines()):toEqual {}
		for _, actor in { "server", "client-1", "client-2" } do
			expect(#printed(place, actor)):toBe(1)
		end
	end)

	it("sends creations, changes, removals and events as one stream", function(own)
		local place, fire, seen = watched(own)
		local server = place.server.engine
		place.server.run(function(): nil
			local item = server.newInstance "Folder"
			item.Name = "A"
			fire("before", item)
			item.Parent = server.service "Workspace"
			item:SetAttribute("Kind", 1)
			fire("after", item)
			item:SetAttribute("Kind", 2)
			item:Destroy()
			fire("gone", item)
			return nil
		end)
		expect(seen()):toEqual {
			"event before nil nil nil",
			"added A 2",
			"event after A 2 Workspace",
			"removed A",
			"event gone A 2 nil",
		}
	end)

	it("gives a change the place of the first change of its member in the frame", function(own)
		local place, fire, seen = watched(own)
		local server = place.server.engine
		local item = server.newInstance "Folder"
		item.Name, item.Parent = "A", server.service "Workspace"
		expect(seen()):toEqual { "added A nil" }
		place.server.run(function(): nil
			fire("first", item)
			item:SetAttribute("Kind", 1)
			fire("second", item)
			item:SetAttribute("Kind", 2)
			return nil
		end)
		expect(seen()):toEqual { "event first A nil Workspace", "A Kind 2", "event second A 2 Workspace" }
	end)

	it("changes an instance that returns before its own signals run, without attribute signals", function(own)
		local place, _, seen = watched(own)
		local server = place.server.engine
		local item = server.newInstance "Folder"
		item.Name, item.Parent = "A", server.service "Workspace"
		seen()
		item.Parent = server.service "ServerStorage"
		expect(seen()):toEqual { "removed A" }
		item:SetAttribute("Kind", 3)
		item.Parent = server.service "Workspace"
		expect(seen()):toEqual { "added A 3" }
	end)

	it("resolves an instance that left the client while its event was under way", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = SERVER .. [[
				event.OnServerEvent:Connect(function(_, stored, destroyed)
					print(stored.Name, stored.Parent, destroyed.Name, destroyed.Parent)
				end)
			]],
		})
		local server, ada = place.server.engine, place.client("client-1").engine
		local items: { [string]: Roblox.Instance } = {}
		for _, name in { "Stored", "Destroyed" } do
			local item = server.newInstance "Folder"
			item.Name, item.Parent = name, server.service "Workspace"
			items[name] = item
		end
		place.sleep(0.1)
		local event = assert(ada.service("ReplicatedStorage"):FindFirstChild "Event")
		local copies = ada.service "Workspace"
		local stored, destroyed = copies:FindFirstChild "Stored", copies:FindFirstChild "Destroyed"
		items.Stored.Parent = server.service "ServerStorage"
		items.Destroyed:Destroy()
		place.step()
		ada.environment.method(event, "FireServer")(event, stored, destroyed)
		place.sleep(0.1)
		expect(printed(place, "server")):toEqual { "Stored ServerStorage Destroyed nil" }
	end)

	it("resolves what the server still holds and refuses what was destroyed long before", function(own)
		local place, fire, seen = watched(own)
		local server = place.server.engine
		local held, gone = server.newInstance "Folder", server.newInstance "Folder"
		held.Name, gone.Name = "Held", "Gone"
		held.Parent, gone.Parent = server.service "Workspace", server.service "Workspace"
		place.sleep(0.1)
		local ada = place.client("client-1").engine
		local copy = assert(ada.service("Workspace"):FindFirstChild "Gone")
		held.Parent = nil
		gone:Destroy()
		fire("soon", gone)
		seen()
		place.sleep(30)
		fire("late", held)
		expect(seen()):toEqual { "event late Held nil nil" }
		local function refused(body: () -> ())
			body()
			local ok, reason = pcall(function(): nil
				place.sleep(0.1)
				return nil
			end)
			expect(ok):toBe(false)
			expect(tostring(reason)):toContain "unsupported_remote_argument: Gone was destroyed more than 1 second ago"
		end
		refused(function()
			fire("late", gone)
		end)
		refused(function()
			local event = assert(ada.service("ReplicatedStorage"):FindFirstChild "Event")
			ada.environment.method(event, "FireServer")(event, copy)
		end)
	end)

	it("sends in a step the work that was done before it", function(own)
		local place, fire = watched(own)
		local server = place.server.engine
		local item = server.newInstance "Folder"
		item.Name, item.Parent = "A", server.service "Workspace"
		fire("now", item)
		place.step()
		expect(printed(place, "client-1")):toEqual { "added A nil", "event now A nil Workspace" }
	end)

	it("sends fresh starter copies after the character, and then what the server did with them", function(own)
		local server = [[
			local event = game:GetService("ReplicatedStorage").Event
			game:GetService("Players").PlayerAdded:Connect(function(player)
				local host, badge = Instance.new("ScreenGui"), Instance.new("TextLabel")
				host.Name, host.ResetOnSpawn, badge.Name = "Host", false, "Badge"
				badge.Parent = host
				host.Parent = player:WaitForChild("PlayerGui")
				player.CharacterAdded:Connect(function()
					event:FireClient(player, "spawn", host)
					task.defer(function()
						local menu = player.PlayerGui.Menu
						badge.Parent = menu
						event:FireClient(player, "copy", menu)
						event:FireClient(player, "badge", badge)
						badge = badge:Clone()
						badge.Parent = host
					end)
				end)
			end)
		]]
		local client = [[
			local gui = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")
			game:GetService("Players").LocalPlayer.CharacterAdded:Connect(function(character)
				print("character", character.Parent)
			end)
			gui.ChildAdded:Connect(function(object)
				print("added", object.Name)
			end)
			game:GetService("ReplicatedStorage").Event.OnClientEvent:Connect(function(label, object)
				print(label, object and object.Name, object and object.Parent)
			end)
		]]
		local place = boot(own, { ["server/b.server.luau"] = server, ["client/b.client.luau"] = client }, nil, {
			ReplicatedStorage = { ["$className"] = "ReplicatedStorage", Event = { ["$className"] = "RemoteEvent" } },
			StarterGui = { ["$className"] = "StarterGui", Menu = { ["$className"] = "ScreenGui" } },
		})
		place.settle()
		local before = #printed(place, "client-1")
		for _ = 1, 2 do
			local player = place.client("client-1").serverPlayer
			local environment = place.server.engine.environment
			place.server.run(function()
				environment.scheduler.wait()
				environment.method(player, "LoadCharacterAsync")(player)
			end)
			place.settle()
			place.sleep(0.1)
		end
		local lines = printed(place, "client-1")
		local expected: { string } = {}
		for _ = 1, 2 do
			table.insert(expected, "spawn Host PlayerGui")
			table.insert(expected, "character Workspace")
			table.insert(expected, "added Menu")
			table.insert(expected, "copy Menu PlayerGui")
			table.insert(expected, "badge Badge Menu")
		end
		expect(table.move(lines, before + 1, #lines, 1, {})):toEqual(expected)
	end)

	it("moves an instance out of ReplicatedFirst with the children that the server has now", function(own)
		local place = boot(own, {}, nil, {
			ReplicatedFirst = {
				["$className"] = "ReplicatedFirst",
				Box = {
					["$className"] = "Folder",
					Gone = { ["$className"] = "Folder" },
					Moved = { ["$className"] = "Folder" },
					Stays = { ["$className"] = "Folder" },
				},
			},
		})
		local server, client = place.server.engine, place.client("client-1").engine
		local box = assert(server.service("ReplicatedFirst"):FindFirstChild "Box")
		local copy = assert(client.service("ReplicatedFirst"):FindFirstChild "Box")
		expect(#copy:GetChildren()):toBe(3)
		assert(box:FindFirstChild "Gone"):Destroy()
		assert(box:FindFirstChild "Moved").Parent = server.service "ServerStorage"
		local late = server.newInstance "Folder"
		late.Name, late.Parent = "Late", box
		place.sleep(0.1)
		expect(#copy:GetChildren()):toBe(3)
		box.Parent = server.service "Workspace"
		place.sleep(0.1)
		expect(client.service("ReplicatedFirst"):FindFirstChild "Box"):toBe(nil)
		local arrived = assert(client.service("Workspace"):FindFirstChild "Box")
		local names: { string } = {}
		for _, child in arrived:GetChildren() do
			table.insert(names, tostring(child.Name))
		end
		table.sort(names)
		expect(names):toEqual { "Late", "Stays" }
	end)

	it("raises for modules that require each other, on every actor", function(own)
		local check = [[
			local shared = game:GetService("ReplicatedStorage")
			print(pcall(require, shared.first))
			print(pcall(require, shared.itself))
			print(require(shared.caught))
		]]
		local place = boot(own, {
			["shared/first.luau"] = "return { require(script.Parent.second) }",
			["shared/second.luau"] = "return { require(script.Parent.first) }",
			["shared/itself.luau"] = "return require(script)",
			["shared/caught.luau"] = "return pcall(require, script.Parent.itself) and 'loaded' or 'refused'",
			["server/a.server.luau"] = check,
			["client/b.client.luau"] = check,
		}, { keepLines = true })
		for _, actor in { "server", "client-1", "client-2" } do
			local lines = printed(place, actor)
			expect(#lines):toBe(3)
			expect(lines[1]):toContain "false Requested module experienced an error while loading"
			expect(lines[2]):toContain "false Requested module experienced an error while loading"
			expect(lines[3]):toBe "refused"
			local raised = 0
			for _, entry in place.diagnostics() do
				if entry.actor == actor and entry.text == "Requested module was required recursively" then
					raised += 1
				end
			end
			expect(raised):toBe(2)
		end
	end)

	it("destroys an old character one second after it left", function(own)
		local place = boot(own, {})
		local server = place.server.engine
		local old = assert(server.service("Workspace"):FindFirstChild "Ada")
		place.respawn "client-1"
		place.sleep(0.8)
		expect(server.environment.isAlive(old)):toBe(true)
		expect(old.Parent):toBeNil()
		place.sleep(0.4)
		expect(server.environment.isAlive(old)):toBe(false)
	end)
end)

return nil
