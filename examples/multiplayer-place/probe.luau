--!strict

local Core = require "../../src/core"

export type Request = { name: string, value: unknown }
export type Probes = { [string]: (value: unknown) -> unknown }

local function show(value: unknown): string
	if type(value) == "string" then
		return value
	end
	if type(value) ~= "table" then
		return tostring(value)
	end
	local keys: { string } = {}
	local parts: { [string]: string } = {}
	for key, item in value do
		local label = if type(key) == "number" then ("%04d"):format(key) else tostring(key)
		table.insert(keys, label)
		parts[label] = (if type(key) == "number" then "" else tostring(key) .. "=") .. show(item)
	end
	table.sort(keys)
	local out: { string } = {}
	for _, key in keys do
		table.insert(out, parts[key])
	end
	return "{" .. table.concat(out, ", ") .. "}"
end

local operation = Core.operation {
	kind = "query",
	name = "probe",
	input = function(value: unknown): Request
		local fields = Core.shape.record(value, "probe")
		assert(type(fields.name) == "string", "a probe needs a name")
		return { name = fields.name, value = fields.value }
	end,
	output = function(value: unknown): string
		assert(type(value) == "string", "a probe answers with text")
		return value
	end,
}

local function endpoint(probes: Probes)
	return Core.bindOperation(operation, function(request: Request): string
		local probe = assert(probes[request.name], "unknown probe " .. request.name)
		return show(probe(request.value))
	end)
end

export type Node = {
	read Name: string,
	read Parent: Node?,
	read ChildAdded: Signal<Node>,
	read ChildRemoved: Signal<Node>,
	read AncestryChanged: Signal<Node, Node?>,
	read GetChildren: (Node) -> { Node },
	read GetAttribute: (Node, string) -> unknown,
}
type Signal<A...> = { read Connect: (Signal<A...>, (A...) -> ()) -> unknown }
export type Spawner = Node & {
	read CharacterAdded: Signal<Node>,
	read CharacterRemoving: Signal<Node>,
	read CharacterAppearanceLoaded: Signal<Node>,
}
export type Board = {
	read GetAttribute: (Board, string) -> unknown,
	read SetAttribute: (Board, string, unknown) -> (),
}
type Owner = { read PlayerGui: Node, read Backpack: Node, read Character: Node }
type Logs = { read GetService: (unknown, string) -> { read GetLogHistory: (unknown) -> { { message: string } } } }

local function dropped(game: Logs, name: unknown): { string }
	local lines: { string } = {}
	for _, entry in game:GetService("LogService"):GetLogHistory() do
		local text = entry.message
		if
			string.find(text, "events dropped)", 1, true) and string.find(text, "." .. tostring(name) .. ";", 1, true)
		then
			table.insert(lines, text)
		end
	end
	return lines
end

local function names(object: Node): { string }
	local found: { string } = {}
	for _, child in object:GetChildren() do
		table.insert(found, child.Name)
	end
	table.sort(found)
	return found
end

local SPAWNED: { [string]: boolean } = { Kept = true, Reset = true, Greeting = true, Wand = true, Marker = true }
local journals: { [string]: { string } } = {}

local function journal(player: Spawner)
	local rows: { string } = {}
	journals[player.Name] = rows
	local function watch(container: Node)
		container.ChildAdded:Connect(function(child)
			if SPAWNED[child.Name] then
				table.insert(rows, "+" .. child.Name)
			end
		end)
		container.ChildRemoved:Connect(function(child)
			if SPAWNED[child.Name] then
				table.insert(rows, "-" .. child.Name)
			end
		end)
	end
	for _, child in player:GetChildren() do
		watch(child)
	end
	player.ChildAdded:Connect(watch)
	player.CharacterRemoving:Connect(function()
		table.insert(rows, "CharacterRemoving")
	end)
	player.AncestryChanged:Connect(function(_, parent)
		table.insert(rows, "player parent " .. tostring(parent))
	end)
	player.CharacterAppearanceLoaded:Connect(function()
		table.insert(rows, "CharacterAppearanceLoaded")
	end)
	player.CharacterAdded:Connect(function(character)
		table.insert(rows, "CharacterAdded parent " .. tostring(character.Parent))
		watch(character)
		character.AncestryChanged:Connect(function(object, parent)
			if object == character then
				table.insert(rows, "character parent " .. tostring(parent))
			end
		end)
	end)
end

local function write(player: Node, text: string)
	table.insert(assert(journals[player.Name], "no journal"), text)
end

local function journaled(name: unknown): { string }
	local rows = assert(journals[tostring(name)], "no journal")
	local copy = table.clone(rows)
	table.clear(rows)
	return copy
end

local function copies(player: Owner): { [string]: string }
	local rows: { [string]: string } = {}
	local places: { [string]: Node } = {
		Kept = player.PlayerGui,
		Reset = player.PlayerGui,
		Greeting = player.PlayerGui,
		Wand = player.Backpack,
		Marker = player.Character,
	}
	for name, container in places do
		local count, tagged = 0, false
		for _, child in container:GetChildren() do
			if child.Name == name then
				count += 1
				tagged = tagged or child:GetAttribute "Server" == true
			end
		end
		rows[name] = tostring(count) .. (if tagged then " tagged" else "")
	end
	return rows
end

return {
	show = show,
	operation = operation,
	endpoint = endpoint,
	dropped = dropped,
	names = names,
	copies = copies,
	journal = journal,
	journaled = journaled,
	write = write,
}
