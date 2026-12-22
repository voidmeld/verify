--!strict
--!nolint DeprecatedApi

local Probe = require "./probe"

local PREFIX = "Order"
local BEATER = "Beater"
local LATE = "event with instances that left long before"
local STEPS = {
	"set after parent",
	"child after parent",
	"child after parent, then destroyed",
	"moved, then destroyed",
	"moved",
	"parents swapped",
	"destroyed by a deferred task",
	"events around a parent",
	"set, event, set, destroyed",
	"make instances",
	"out and back",
	"set, then out and back",
	"event, then destroyed",
	"destroyed, then event",
	"moved, event, moved back",
	"stored, then event",
	"set, then destroyed",
	"event with instances that left before",
	"event with a child of a stored instance",
	"stored instance returned with a change",
	"event, then set",
	"set, then event",
	"set, event, another set",
	"event, then rename",
	"event, then position",
	"event, then value",
	"event, then tag",
	"child moved out, then parent destroyed",
	"new child, then parent stored",
	"taken out of the place",
	"moved out of ReplicatedFirst",
	"changed in ReplicatedFirst",
	"moved out of ReplicatedFirst after the change",
	"child moved out of ReplicatedFirst",
	"moved into ReplicatedFirst",
	"moved out of ReplicatedFirst again",
}

local function steps(): { [string]: () -> () }
	local globals = getfenv(0)
	local game, task, Instance, Vector3 = globals.game, globals.task, globals.Instance, globals.Vector3
	local workspace, stored = game:GetService "Workspace", game:GetService "ServerStorage"
	local lobby = game:GetService("ReplicatedStorage"):WaitForChild "Lobby"
	local first = game:GetService "ReplicatedFirst"
	local kept = globals.table.create(16)
	local function new(name: string)
		local item = Instance.new "Folder"
		item.Name = PREFIX .. name
		return item
	end
	local function made(name: string)
		local item = new(name)
		item.Parent = workspace
		return item
	end
	local function fire(label: string, item: unknown)
		lobby.Trace:FireAllClients(label, item)
	end
	return {
		["set after parent"] = function()
			local item = made "A"
			item:SetAttribute("Kind", "late")
			item.Name = PREFIX .. "Renamed"
		end,
		["child after parent"] = function()
			new("Child").Parent = made "B"
		end,
		["child after parent, then destroyed"] = function()
			local item = made "C"
			new("Child").Parent = item
			item:Destroy()
		end,
		["moved, then destroyed"] = function()
			local item = made "D"
			item.Parent = lobby
			item:Destroy()
		end,
		moved = function()
			made("E").Parent = lobby
		end,
		["parents swapped"] = function()
			local first, second = made "F", new "G"
			second.Parent = first
			second.Parent = workspace
			first.Parent = second
		end,
		["destroyed by a deferred task"] = function()
			local item = made "H"
			task.defer(function()
				item:Destroy()
			end)
		end,
		["events around a parent"] = function()
			local item = new "I"
			fire("before", item)
			item.Parent = workspace
			fire("after", item)
		end,
		["set, event, set, destroyed"] = function()
			local item = made "J"
			item:SetAttribute("Kind", 1)
			fire("event", item)
			item:SetAttribute("Kind", 2)
			item:Destroy()
		end,
		["make instances"] = function()
			for index = 1, 15 do
				local item = new("Kept" .. index)
				item:SetAttribute("Kind", "old")
				new("Child").Parent = item
				item.Parent = workspace
				kept[index] = item
			end
			local part, text = Instance.new "Part", Instance.new "StringValue"
			part.Name, text.Name = PREFIX .. "Part", PREFIX .. "Text"
			part.Anchored = true
			part.Parent, text.Parent = workspace, workspace
			kept.part, kept.text = part, text
		end,
		["out and back"] = function()
			kept[1].Parent = stored
			kept[1].Parent = workspace
		end,
		["set, then out and back"] = function()
			kept[15]:SetAttribute("Kind", "new")
			kept[15].Parent = stored
			kept[15].Parent = workspace
		end,
		["event, then destroyed"] = function()
			fire("event", kept[2])
			kept[2]:Destroy()
		end,
		["destroyed, then event"] = function()
			kept[3]:Destroy()
			fire("event", kept[3])
		end,
		["set, then destroyed"] = function()
			kept[4]:SetAttribute("Kind", "new")
			kept[4]:Destroy()
		end,
		["moved, event, moved back"] = function()
			kept[5].Parent = lobby
			fire("event", kept[5])
			kept[5].Parent = workspace
		end,
		["stored, then event"] = function()
			kept[6].Parent = stored
			fire("event", kept[6])
		end,
		["event with instances that left before"] = function()
			fire("stored", kept[6])
			fire("destroyed", kept[4])
		end,
		["taken out of the place"] = function()
			kept[12].Parent = nil
		end,
		["moved out of ReplicatedFirst"] = function()
			first.OrderEarly1.Parent = workspace
		end,
		["changed in ReplicatedFirst"] = function()
			first.OrderEarly2:SetAttribute("Kind", "new")
			first.OrderEarly2.OrderChild:Destroy()
			new("Extra").Parent = first.OrderEarly2
		end,
		["moved out of ReplicatedFirst after the change"] = function()
			first.OrderEarly2.Parent = workspace
		end,
		["child moved out of ReplicatedFirst"] = function()
			first.OrderEarly3.OrderChild.Parent = workspace
		end,
		["moved into ReplicatedFirst"] = function()
			kept[11].Parent = first
		end,
		["moved out of ReplicatedFirst again"] = function()
			kept[11].Parent = workspace
		end,
		[LATE] = function()
			fire("stored", kept[7])
			fire("taken out", kept[12])
		end,
		["event with a child of a stored instance"] = function()
			local child = kept[7]:FindFirstChild(PREFIX .. "Child")
			kept[7].Parent = stored
			fire("event", child)
		end,
		["stored instance returned with a change"] = function()
			kept[6]:SetAttribute("Kind", "new")
			kept[6].Parent = workspace
		end,
		["event, then set"] = function()
			fire("event", kept[8])
			kept[8]:SetAttribute("Kind", "new")
		end,
		["set, then event"] = function()
			kept[9]:SetAttribute("Kind", "new")
			fire("event", kept[9])
		end,
		["set, event, another set"] = function()
			kept[10]:SetAttribute("Other", 1)
			fire("event", kept[10])
			kept[10]:SetAttribute("Kind", "new")
			kept[10]:SetAttribute("Other", 2)
		end,
		["event, then rename"] = function()
			fire("event", kept[11])
			kept[11].Name = PREFIX .. "Renamed"
		end,
		["event, then position"] = function()
			fire("event", kept.part)
			kept.part.Position = Vector3.new(0, 70, 0)
		end,
		["event, then value"] = function()
			fire("event", kept.text)
			kept.text.Value = "new"
		end,
		["event, then tag"] = function()
			fire("event", kept[12])
			kept[12]:AddTag "Hot"
		end,
		["child moved out, then parent destroyed"] = function()
			kept[13]:FindFirstChild(PREFIX .. "Child").Parent = kept[14]
			kept[13]:Destroy()
		end,
		["new child, then parent stored"] = function()
			new("Grandchild").Parent = kept[14]
			kept[14].Parent = stored
		end,
	}
end

local function respawn(player)
	local globals = getfenv(0)
	local game, task, Instance = globals.game, globals.task, globals.Instance
	local trace = game:GetService("ReplicatedStorage"):WaitForChild("Lobby").Trace
	local function interface(name: string, resets: boolean, parent)
		local gui = Instance.new "ScreenGui"
		gui.Name, gui.ResetOnSpawn = PREFIX .. name, resets
		gui.Parent = parent
		return gui
	end
	local host = interface("Host", false, player.PlayerGui)
	local badge = Instance.new "Folder"
	badge.Name = PREFIX .. "Badge"
	badge.Parent = host
	interface("Menu", true, game:GetService "StarterGui")
	task.wait(0.1)
	player.CharacterAdded:Once(function()
		trace:FireClient(player, "added", host)
		task.defer(function()
			local menu = player.PlayerGui[PREFIX .. "Menu"]
			badge.Parent = menu
			trace:FireClient(player, "copy", menu)
			menu:SetAttribute("Kind", "new")
			trace:FireClient(player, "badge", badge)
			host:SetAttribute("Kind", "new")
			trace:FireClient(player, "host", host)
		end)
	end)
	player:LoadCharacter()
end

local function ours(name: string): boolean
	return string.sub(name, 1, #PREFIX) == PREFIX
end

local function entered(object: Probe.Node): string
	return ("+%s in %s with %d children, %s"):format(
		object.Name,
		assert(object.Parent).Name,
		#object:GetChildren(),
		tostring(object:GetAttribute "Kind")
	)
end

local function trace(): () -> { string }
	local globals = getfenv(0)
	local game = globals.game
	local lobby = game:GetService("ReplicatedStorage"):WaitForChild "Lobby"
	local rows: { string } = {}
	local player = game:GetService("Players").LocalPlayer
	player.CharacterAdded:Connect(function(character)
		table.insert(rows, "character in " .. tostring(character.Parent))
	end)
	for _, root in { game:GetService "Workspace", lobby, player.PlayerGui } do
		root.DescendantAdded:Connect(function(object)
			if not ours(object.Name) then
				return
			end
			table.insert(rows, entered(object))
			object.AttributeChanged:Connect(function(name)
				table.insert(rows, ("%s.%s %s"):format(object.Name, name, tostring(object:GetAttribute(name))))
			end)
		end)
		root.DescendantRemoving:Connect(function(object)
			if ours(object.Name) then
				table.insert(rows, "-" .. object.Name)
			end
		end)
	end
	lobby.Trace.OnClientEvent:Connect(function(label, object)
		if object == nil then
			table.insert(rows, label .. " without an instance")
			return
		end
		local fields = { label, object.Name, "in", tostring(object.Parent) }
		if object:IsA "Part" then
			table.insert(fields, tostring(object.Position))
		elseif object:IsA "StringValue" then
			table.insert(fields, if object.Value == "" then "empty" else object.Value)
		else
			for _, name in { "Kind", "Other" } do
				table.insert(fields, tostring(object:GetAttribute(name)))
			end
			table.insert(fields, tostring(object:HasTag "Hot"))
		end
		table.insert(rows, table.concat(fields, " "))
	end)
	return function(): { string }
		local seen = rows
		rows = {}
		return seen
	end
end

type Script = { read Name: string }

local function beats(own: Script?, side: "server" | "client"): boolean
	local globals = getfenv(0)
	local running = own or globals.script
	if running == nil or running.Name ~= BEATER then
		return false
	end
	local game = globals.game
	local board = if side == "server" then game:GetService "Workspace" else game:GetService("Players").LocalPlayer
	local visit = (board:GetAttribute "Visits" or 0) + 1
	board:SetAttribute("Visits", visit)
	game:GetService("RunService").Heartbeat:Connect(function()
		board:SetAttribute("Beat", visit)
	end)
	return true
end

local function beating(board: Probe.Board): string
	local visit = board:GetAttribute "Beat"
	board:SetAttribute("Beat", nil)
	return if visit == nil then "stopped" else "visit " .. tostring(visit)
end

return {
	STEPS = STEPS,
	LATE = LATE,
	BEATER = BEATER,
	steps = steps,
	respawn = respawn,
	trace = trace,
	beats = beats,
	beating = beating,
}
