--!strict
--!nolint DeprecatedApi

local Probe = require "./probe"

local PREFIX, BEATER, LATE = "Order", "Beater", "event with instances that left long before"
local PROGRAM = table.concat({
	"set after parent=n A w;a A Kind late;k A Name OrderRenamed|child after parent=n B w;c Child B",
	"child after parent, then destroyed=n C w;c Child C;d C|moved, then destroyed=n D w;p D l;d D|moved=n E w;p E l",
	"parents swapped=n F w;n G -;p G F;p G w;p F G|destroyed by a deferred task=n H w;df H",
	"events around a parent=n I -;f before I;p I w;f after I|set, event, set, destroyed=n J w;a J Kind 1;f event J;a J Kind 2;d J",
	"make instances=mk|out and back=p 1 s;p 1 w|set, then out and back=a 15 Kind new;p 15 s;p 15 w",
	"event, then destroyed=f event 2;d 2|destroyed, then event=d 3;f event 3|moved, event, moved back=p 5 l;f event 5;p 5 w",
	"stored, then event=p 6 s;f event 6|set, then destroyed=a 4 Kind new;d 4|event with instances that left before=f stored 6;f destroyed 4",
	"event with a child of a stored instance=sc|stored instance returned with a change=a 6 Kind new;p 6 w",
	"event, then set=f event 8;a 8 Kind new|set, then event=a 9 Kind new;f event 9",
	"set, event, another set=a 10 Other 1;f event 10;a 10 Kind new;a 10 Other 2|event, then rename=f event 11;k 11 Name OrderRenamed",
	"event, then position=f event part;pos|event, then value=f event text;k text Value new|event, then tag=f event 12;t 12 Hot",
	"child moved out, then parent destroyed=p c13 14;d 13|new child, then parent stored=c Grandchild 14;p 14 s",
	"taken out of the place=p 12 -|moved out of ReplicatedFirst=p e1 w|changed in ReplicatedFirst=a e2 Kind new;d e2c;c Extra e2",
	"moved out of ReplicatedFirst after the change=p e2 w|child moved out of ReplicatedFirst=p e3c w",
	"moved into ReplicatedFirst=p 11 r|moved out of ReplicatedFirst again=p 11 w",
}, "|")
local STEPS: { string }, SPECS: { [string]: string } = {}, { [LATE] = "f stored 7;f taken_out 12" }
for _, pair in string.split(PROGRAM, "|") do
	local name, prog = string.match(pair, "^([^=]+)=(.+)$")
	if name and prog then
		table.insert(STEPS, name)
		SPECS[name] = prog
	end
end

local function steps(): { [string]: () -> () }
	local g = getfenv(0)
	local game, task, new, Vector3 = g.game, g.task, g.Instance.new, g.Vector3
	local ws, ss = game:GetService "Workspace", game:GetService "ServerStorage"
	local lobby, rf = game:GetService("ReplicatedStorage"):WaitForChild "Lobby", game:GetService "ReplicatedFirst"
	local kept = g.table.create(16)
	local places = { w = ws, s = ss, l = lobby, r = rf }
	local function make(class: string, name: string, parent: unknown)
		local item = new(class)
		item.Name, item.Parent = name, parent
		return item
	end
	local function mk(name: string, parent: unknown)
		return make("Folder", PREFIX .. name, parent)
	end
	local function fire(label: string, item: unknown)
		lobby.Trace:FireAllClients(label, item)
	end
	local function ref(k: string)
		return if k == "e1"
			then rf.OrderEarly1
			elseif k == "e2" then rf.OrderEarly2
			elseif k == "e2c" then rf.OrderEarly2.OrderChild
			elseif k == "e3c" then rf.OrderEarly3.OrderChild
			else kept[k]
	end
	local function run(prog: string)
		for _, cmd in string.split(prog, ";") do
			local p = string.split(cmd, " ")
			local op = p[1]
			if op == "mk" then
				for i = 1, 15 do
					local item = mk("Kept" .. i, nil)
					item:SetAttribute("Kind", "old")
					mk("Child", item)
					item.Parent, kept[tostring(i)] = ws, item
				end
				local part = make("Part", PREFIX .. "Part", nil)
				part.Anchored, part.Parent = true, ws
				kept.part, kept.text = part, make("StringValue", PREFIX .. "Text", ws)
			elseif op == "sc" then
				local item = kept["7"]
				local child = item:FindFirstChild(PREFIX .. "Child")
				item.Parent = ss
				fire("event", child)
			elseif op == "pos" then
				kept.part.Position = Vector3.new(0, 70, 0)
			elseif op == "n" then
				kept[p[2]] = mk(p[2], places[p[3]])
			elseif op == "p" then
				local t = if p[2] == "c13" then kept["13"]:FindFirstChild(PREFIX .. "Child") else ref(p[2])
				t.Parent = if p[3] == "-" then nil else (places[p[3]] or kept[p[3]])
			elseif op == "a" then
				ref(p[2]):SetAttribute(p[3], tonumber(p[4]) or p[4])
			elseif op == "f" then
				fire(p[2]:gsub("_", " "), ref(p[3]))
			elseif op == "d" then
				ref(p[2]):Destroy()
			elseif op == "df" then
				local item = ref(p[2])
				task.defer(function()
					item:Destroy()
				end)
			elseif op == "c" then
				mk(p[2], ref(p[3]))
			elseif op == "k" then
				ref(p[2])[p[3]] = p[4]
			elseif op == "t" then
				ref(p[2]):AddTag(p[3])
			end
		end
	end
	local handlers: { [string]: () -> () } = {}
	for name, prog in SPECS do
		handlers[name] = function()
			run(prog)
		end
	end
	return handlers
end

local function respawn(player)
	local g = getfenv(0)
	local game, task, new = g.game, g.task, g.Instance.new
	local trace = game:GetService("ReplicatedStorage"):WaitForChild("Lobby").Trace
	local function gui(name: string, resets: boolean, parent)
		local item = new "ScreenGui"
		item.Name, item.ResetOnSpawn, item.Parent = PREFIX .. name, resets, parent
		return item
	end
	local host = gui("Host", false, player.PlayerGui)
	local badge = new "Folder"
	badge.Name, badge.Parent = PREFIX .. "Badge", host
	gui("Menu", true, game:GetService "StarterGui")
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

local function trace(): () -> { string }
	local game = getfenv(0).game
	local lobby, rows, player =
		game:GetService("ReplicatedStorage"):WaitForChild "Lobby", {}, game:GetService("Players").LocalPlayer
	player.CharacterAdded:Connect(function(ch)
		table.insert(rows, "character in " .. tostring(ch.Parent))
	end)
	local function entered(o: Probe.Node): string
		return ("+%s in %s with %d children, %s"):format(
			o.Name,
			assert(o.Parent).Name,
			#o:GetChildren(),
			tostring(o:GetAttribute "Kind")
		)
	end
	for _, root in { game:GetService "Workspace", lobby, player.PlayerGui } do
		root.DescendantAdded:Connect(function(o)
			if string.sub(o.Name, 1, #PREFIX) ~= PREFIX then
				return
			end
			table.insert(rows, entered(o))
			o.AttributeChanged:Connect(function(n)
				table.insert(rows, ("%s.%s %s"):format(o.Name, n, tostring(o:GetAttribute(n))))
			end)
		end)
		root.DescendantRemoving:Connect(function(o)
			if string.sub(o.Name, 1, #PREFIX) == PREFIX then
				table.insert(rows, "-" .. o.Name)
			end
		end)
	end
	lobby.Trace.OnClientEvent:Connect(function(label, o)
		if o == nil then
			table.insert(rows, label .. " without an instance")
			return
		end
		local tail = if o:IsA "Part"
			then tostring(o.Position)
			elseif o:IsA "StringValue" then (if o.Value == "" then "empty" else o.Value)
			else ("%s %s %s"):format(
				tostring(o:GetAttribute "Kind"),
				tostring(o:GetAttribute "Other"),
				tostring(o:HasTag "Hot")
			)
		table.insert(rows, ("%s %s in %s %s"):format(label, o.Name, tostring(o.Parent), tail))
	end)
	return function(): { string }
		local seen = rows
		rows = {}
		return seen
	end
end

local function beats(own: { read Name: string }?, side: "server" | "client"): boolean
	local g = getfenv(0)
	local running = own or g.script
	if running == nil or running.Name ~= BEATER then
		return false
	end
	local game = g.game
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

local function move(body, value: unknown, resolve: (unknown) -> unknown): unknown
	if value == "out and back" then
		local parent = body.Parent
		body.Parent = nil
		body.Parent = parent
	else
		body.Parent = resolve(value)
	end
	return value
end

local M = { STEPS = STEPS, LATE = LATE, BEATER = BEATER, steps = steps, respawn = respawn, trace = trace }
M.beats, M.beating, M.move = beats, beating, move
return M
