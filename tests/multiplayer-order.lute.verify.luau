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

local function watched(own: (() -> ()) -> ()): (Place, (label: string, object: unknown) -> (), () -> { string })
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

	it("sends in a step the work that was done before it", function(own)
		local place, fire = watched(own)
		local server = place.server.engine
		local item = server.newInstance "Folder"
		item.Name, item.Parent = "A", server.service "Workspace"
		fire("now", item)
		place.step()
		expect(printed(place, "client-1")):toEqual { "added A nil", "event now A nil Workspace" }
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
