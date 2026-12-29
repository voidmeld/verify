--!strict
--!nolint DeprecatedApi

local Core = require "../../src/core"

export type Request = { name: string, value: unknown }
export type Probes = { [string]: (value: unknown) -> unknown }
type Signal<A...> = { read Connect: (Signal<A...>, (A...) -> ()) -> unknown }
export type Node = {
	read Name: string,
	read Parent: Node?,
	read ChildAdded: Signal<Node>,
	read ChildRemoved: Signal<Node>,
	read AncestryChanged: Signal<Node, Node?>,
	read GetChildren: (Node) -> { Node },
	read GetAttribute: (Node, string) -> unknown,
}
export type Spawner = Node & {
	read CharacterAdded: Signal<Node>,
	read CharacterRemoving: Signal<Node>,
	read CharacterAppearanceLoaded: Signal<Node>,
}
export type Board = { read GetAttribute: (Board, string) -> unknown, read SetAttribute: (Board, string, unknown) -> () }

local function show(value: unknown): string
	if type(value) ~= "table" then
		return tostring(value)
	end
	local keys: { string }, parts: { [string]: string } = {}, {}
	for key, item in value do
		local label = if type(key) == "number" then ("%04d"):format(key) else tostring(key)
		table.insert(keys, label)
		parts[label] = (if type(key) == "number" then "" else tostring(key) .. "=") .. show(item)
	end
	table.sort(keys)
	for i, key in keys do
		keys[i] = parts[key]
	end
	return "{" .. table.concat(keys, ", ") .. "}"
end

local function make(class: string, name: string, parent: unknown)
	local item = getfenv(0).Instance.new(class)
	item.Name, item.Parent = name, parent
	return item
end

local operation = Core.operation {
	kind = "query",
	name = "probe",
	input = function(value: unknown): Request
		local f = Core.shape.record(value, "probe")
		assert(type(f.name) == "string", "a probe needs a name")
		return { name = f.name, value = f.value }
	end,
	output = function(value: unknown): string
		assert(type(value) == "string", "a probe answers with text")
		return value
	end,
}

local function endpoint(probes: Probes | (name: string, value: unknown) -> unknown)
	return Core.bindOperation(operation, function(req: Request): string
		return show(
			if type(probes) == "function"
				then probes(req.name, req.value)
				else assert(probes[req.name], "unknown probe " .. req.name)(req.value)
		)
	end)
end

local function dropped(
	game: {
		read GetService: (unknown, string) -> { read GetLogHistory: (unknown) -> { { message: string } } },
	},
	name: unknown
): { string }
	local lines: { string }, needle = {}, "." .. tostring(name) .. ";"
	for _, entry in game:GetService("LogService"):GetLogHistory() do
		if string.find(entry.message, "events dropped)", 1, true) and string.find(entry.message, needle, 1, true) then
			table.insert(lines, entry.message)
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
	local function add(text: string)
		table.insert(rows, text)
	end
	local function watch(c: Node)
		for _, pair in { { s = c.ChildAdded, p = "+" }, { s = c.ChildRemoved, p = "-" } } do
			pair.s:Connect(function(child)
				if SPAWNED[child.Name] then
					add(pair.p .. child.Name)
				end
			end)
		end
	end
	for _, child in player:GetChildren() do
		watch(child)
	end
	player.ChildAdded:Connect(watch)
	player.CharacterRemoving:Connect(function()
		add "CharacterRemoving"
	end)
	player.AncestryChanged:Connect(function(_, parent)
		add("player parent " .. tostring(parent))
	end)
	player.CharacterAppearanceLoaded:Connect(function()
		add "CharacterAppearanceLoaded"
	end)
	player.CharacterAdded:Connect(function(ch)
		add("CharacterAdded parent " .. tostring(ch.Parent))
		watch(ch)
		ch.AncestryChanged:Connect(function(obj, parent)
			if obj == ch then
				add("character parent " .. tostring(parent))
			end
		end)
	end)
end

local function write(player: Node, text: string)
	table.insert(assert(journals[player.Name], "no journal"), text)
end

local function drain<T>(list: { T }): { T }
	local copy = table.clone(list)
	table.clear(list)
	return copy
end

local function journaled(name: unknown): { string }
	return drain(assert(journals[tostring(name)], "no journal"))
end

local function copies(p: { read PlayerGui: Node, read Backpack: Node, read Character: Node }): { [string]: string }
	local rows: { [string]: string } = {}
	local places: { [string]: Node } =
		{ Kept = p.PlayerGui, Reset = p.PlayerGui, Greeting = p.PlayerGui, Wand = p.Backpack, Marker = p.Character }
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

local function invoke(needle: string, fn: (...unknown) -> unknown, ...: unknown): { unknown }
	local ok, answer = pcall(fn, ...)
	return { ok, if ok then answer else (string.find(tostring(answer), needle, 1, true) ~= nil) }
end

local M = {
	show = show,
	make = make,
	operation = operation,
	endpoint = endpoint,
	dropped = dropped,
	names = names,
	copies = copies,
}
M.journal, M.journaled, M.write, M.drain, M.invoke = journal, journaled, write, drain, invoke
return M
