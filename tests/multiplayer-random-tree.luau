--!strict

local Generator = require "../src/core/random"
local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

type Instance = Roblox.Instance
type Actor = Roblox.MultiplayerPlaceActor
type Client = Roblox.MultiplayerPlaceClient
export type Outcome = { compared: number, changes: number, differences: { string } }

local CLASSES = { "Folder", "Model", "Part", "Part", "Part", "ObjectValue", "IntValue", "WeldConstraint", "Attachment" }
local ROOTS = { "Workspace", "ReplicatedStorage", "Lighting", "Players" }
local PRIVATE: { [string]: boolean } = { Camera = true, PlayerScripts = true, PlayerGui = true }
local VISIBLE: { [string]: { string } } = {
	Part = { "Transparency", "Anchored", "CFrame" },
	IntValue = { "Value" },
	Humanoid = { "Health" },
}
local REFERENCES: { [string]: { string } } = { ObjectValue = { "Value" }, WeldConstraint = { "Part0", "Part1" } }
local SETTLING_FRAMES = 12

local function key(object: Instance): string
	local id = object:GetAttribute "Id"
	return if type(id) == "string" then id else tostring(object.Name)
end

local function describe(actor: Actor, root: Instance): { [string]: number }
	local environment = actor.engine.environment
	local lines: { [string]: number } = {}
	local function reference(object: Instance, name: string): string
		local value = object[name]
		if value == nil then
			return "none"
		end
		local target = environment.assertInstance(value)
		local shown = target:IsDescendantOf(actor.engine.service "Workspace")
			or target:IsDescendantOf(actor.engine.service "ReplicatedStorage")
			or target:IsDescendantOf(actor.engine.service "Lighting")
		return if shown then key(target) else "none"
	end
	local function visit(object: Instance, path: string)
		if PRIVATE[object.ClassName] then
			return
		end
		local parts = { path .. "/" .. key(object), object.ClassName, tostring(object.Name) }
		local attributes: { string } = {}
		for name, value in object:GetAttributes() do
			table.insert(attributes, name .. "=" .. tostring(value))
		end
		table.sort(attributes)
		table.insert(parts, table.concat(attributes, ","))
		local tags: { string } = object:GetTags()
		table.sort(tags)
		table.insert(parts, table.concat(tags, ","))
		local shown: { string } = VISIBLE[object.ClassName] or {}
		for _, name in shown do
			table.insert(parts, name .. "=" .. tostring(object[name]))
		end
		local referring: { string } = REFERENCES[object.ClassName] or {}
		for _, name in referring do
			table.insert(parts, name .. "=>" .. reference(object, name))
		end
		local line = table.concat(parts, " | ")
		local seen: number = lines[line] or 0
		lines[line] = seen + 1
		for _, child in object:GetChildren() do
			visit(child, path .. "/" .. key(object))
		end
	end
	visit(root, "")
	return lines
end

local function interfaces(actor: Actor, player: Instance): { [string]: number }
	local found: { [string]: number } = {}
	for _, gui in assert(actor.engine.environment.childWhichIsA(player, "PlayerGui")):GetChildren() do
		for line, count in describe(actor, gui) do
			local seen: number = found[line] or 0
			found[line] = seen + count
		end
	end
	return found
end

local function compare(place: Roblox.MultiplayerPlace, label: string, differences: { string }): number
	local compared = 0
	local function against(client: Client, wanted: { [string]: number }, found: { [string]: number })
		for line, count in wanted do
			compared += count
			if found[line] ~= count then
				table.insert(differences, ("%s: %s lacks %s"):format(label, client.actor, line))
			end
		end
		for line, count in found do
			if wanted[line] ~= count then
				table.insert(differences, ("%s: %s has extra %s"):format(label, client.actor, line))
			end
		end
	end
	for _, name in ROOTS do
		local wanted = describe(place.server, place.server.engine.service(name))
		for _, client in place.clients() do
			against(client, wanted, describe(client, client.engine.service(name)))
		end
	end
	for _, client in place.clients() do
		against(client, interfaces(place.server, client.serverPlayer), interfaces(client, client.player))
	end
	return compared
end

local function run(own: (() -> ...unknown) -> (), seed: number, frames: number): Outcome
	local next = Generator.generator(Generator.derive(seed, "changes")).next
	local function pick<T>(items: { T }): T
		return items[1 + math.floor(next() * #items)]
	end
	local place = boot(own, {}, {
		seed = seed,
		network = if seed % 3 == 0 then { delaySeconds = { minimum = 0, maximum = 0.12 } } else nil,
	})
	local server = place.server
	local engine, environment = server.engine, server.engine.environment
	local types = engine.datatypes
	local storage = engine.service "ServerStorage"
	local replicated = { engine.service "Workspace", engine.service "ReplicatedStorage", engine.service "Lighting" }
	local containers = table.clone(replicated)
	table.insert(containers, engine.service "ReplicatedFirst")
	local objects: { Instance } = {}
	local changes, created = 0, 0
	local differences: { string } = {}
	local event = engine.newInstance "RemoteEvent"
	event.Name, event.Parent = "Parcel", replicated[2]
	local menu = engine.newInstance "ScreenGui"
	menu.Name, menu.Parent = "Menu", engine.service "StarterGui"
	engine.newInstance("Frame").Parent = menu
	local sent, heard: { [Client]: number } = 0, {}
	local function send(client: Client, object: Instance)
		sent += 1
		environment.method(event, "FireClient")(event, client.serverPlayer, sent, key(object), object)
	end
	local function listen(client: Client)
		heard[client] = 0
		local own = client.engine.environment
		local parcel = assert(client.engine.service("ReplicatedStorage"):FindFirstChild "Parcel")
		own.connect(parcel.OnClientEvent, function(index, wanted, object)
			assert(type(index) == "number" and type(wanted) == "string")
			if object == nil or key(own.assertInstance(object)) ~= wanted then
				table.insert(differences, ("seed %d: %s lost %s in event %d"):format(seed, client.actor, wanted, index))
			end
			if index <= heard[client] then
				table.insert(differences, ("seed %d: %s got event %d late"):format(seed, client.actor, index))
			end
			heard[client] = index
		end)
	end
	local function dress(client: Client)
		local player = client.serverPlayer
		local gui = assert(environment.childWhichIsA(player, "PlayerGui"))
		local host, badge = engine.newInstance "ScreenGui", engine.newInstance "Folder"
		host.Name, host.ResetOnSpawn = "Host", false
		badge.Name, badge.Parent = "Badge", host
		host.Parent = gui
		environment.connect(player.CharacterAdded, function()
			environment.scheduler.defer(function()
				local copy = assert(gui:FindFirstChild "Menu", "a spawn copies the starter interface")
				if environment.isAlive(badge) then
					badge.Parent = copy
				end
				if heard[client] then
					send(client, copy)
				end
				badge = engine.newInstance "Folder"
				badge.Name, badge.Parent = "Badge", host
			end)
		end)
	end
	place.sleep(0.5)
	for _, client in place.clients() do
		listen(client)
		dress(client)
	end

	local function alive(object: Instance): boolean
		return environment.isAlive(object)
	end
	local function living(): { Instance }
		local kept: { Instance } = {}
		for _, object in objects do
			if alive(object) then
				table.insert(kept, object)
			end
		end
		objects = kept
		return kept
	end
	local function destination(object: Instance?): Instance?
		local roll = next()
		if roll < 0.07 then
			return nil
		elseif roll < 0.17 then
			return storage
		elseif roll < 0.4 then
			return pick(containers)
		end
		local candidate = if #objects > 0 then pick(objects) else containers[1]
		if object and (candidate == object or candidate:IsDescendantOf(object)) then
			return containers[1]
		end
		return candidate
	end
	local function position(): unknown
		return types.CFrame.new(math.floor(next() * 200), math.floor(next() * 50), math.floor(next() * 200))
	end
	local function create()
		created += 1
		local object = engine.newInstance(pick(CLASSES))
		object.Name = pick { "A", "B", "C", "D" }
		object:SetAttribute("Id", ("%s%d"):format(object.ClassName, created))
		if object.ClassName == "Part" then
			object.Anchored = next() < 0.5
		end
		local target = destination(nil)
		table.insert(objects, object)
		object.Parent = target
	end
	local kinds: { (Instance) -> () } = {
		function(object)
			object.Parent = destination(object)
		end,
		function(object)
			object.Parent = destination(object)
			object.Parent = destination(object)
		end,
		function(object)
			object:SetAttribute(pick { "X", "Y" }, if next() < 0.4 then nil else math.floor(next() * 100))
		end,
		function(object)
			if next() < 0.5 then
				object:AddTag(pick { "Red", "Blue" })
			else
				object:RemoveTag(pick { "Red", "Blue" })
			end
		end,
		function(object)
			object.Name = pick { "A", "B", "C", "D" }
		end,
		function(object)
			local referring = REFERENCES[object.ClassName]
			if referring then
				local parts: { Instance } = {}
				for _, candidate in objects do
					if object.ClassName == "ObjectValue" or candidate.ClassName == "Part" then
						table.insert(parts, candidate)
					end
				end
				object[pick(referring)] = if #parts == 0 or next() < 0.2 then nil else pick(parts)
			elseif object.ClassName == "IntValue" then
				object.Value = math.floor(next() * 100)
			elseif object.ClassName == "Part" then
				object.Transparency = math.floor(next() * 4) / 4
				object.Anchored = next() < 0.4
			end
		end,
		function(object)
			if object.ClassName == "Part" then
				object.CFrame = position()
			end
		end,
		function(object)
			if object.ClassName == "Part" then
				local clients = place.clients()
				pcall(
					environment.method(object, "SetNetworkOwner"),
					object,
					if #clients == 0 or next() < 0.2 then nil else pick(clients).serverPlayer
				)
			end
		end,
		function(object)
			for _, container in replicated do
				if object:IsDescendantOf(container) then
					for _, client in place.clients() do
						if heard[client] then
							send(client, object)
						end
					end
				end
			end
		end,
		function(object)
			if next() < 0.35 then
				object:Destroy()
			elseif next() < 0.2 then
				object:ClearAllChildren()
			end
		end,
	}
	local function change()
		changes += 1
		local objectsNow = living()
		if #objectsNow == 0 or next() < 0.3 then
			create()
		else
			pick(kinds)(pick(objectsNow))
		end
	end
	local function ownerOf(object: Instance): unknown
		local ok, owner = pcall(environment.method(object, "GetNetworkOwner"), object)
		return if ok then owner else nil
	end
	local function drive(client: Client)
		local moving: { [string]: boolean } = {}
		for _, object in living() do
			if object.ClassName == "Part" and ownerOf(object) == client.serverPlayer and next() < 0.6 then
				moving[key(object)] = true
			end
		end
		client.run(function()
			for _, copy in client.engine.service("Workspace"):GetDescendants() do
				if moving[key(copy)] and copy.ClassName == "Part" and copy.Anchored == false then
					changes += 1
					copy.CFrame = client.engine.datatypes.CFrame.new(math.floor(next() * 200), 7, 7)
				end
			end
			local character = client.player.Character
			if character ~= nil and next() < 0.5 then
				local root = client.engine.environment.assertInstance(character):FindFirstChild "HumanoidRootPart"
				if root then
					root.CFrame = client.engine.datatypes.CFrame.new(math.floor(next() * 200), 9, 9)
				end
			end
		end)
	end

	for frame = 1, frames do
		server.run(function()
			for _ = 1, math.floor(next() * 7) do
				change()
			end
			if next() < 0.08 then
				local player = pick(place.clients()).serverPlayer
				local character = player.Character
				if character ~= nil then
					local model = environment.assertInstance(character)
					environment.method(model, "PivotTo")(model, position())
				end
			end
		end)
		for _, client in place.clients() do
			drive(client)
		end
		if next() < 0.05 then
			place.respawn(pick(place.clients()).actor)
		end
		if frame == math.floor(frames / 3) then
			dress(place.join { name = "Cy", userId = 3 })
		elseif frame == math.floor(frames / 2) then
			place.disconnect "client-2"
		elseif frame == math.floor(frames * 2 / 3) then
			dress(place.rejoin "client-2")
		end
		place.step()
	end
	for _ = 1, SETTLING_FRAMES do
		place.step()
	end
	place.settle()
	place.sleep(0.5)
	local compared = compare(place, "seed " .. tostring(seed), differences)
	return { compared = compared, changes = changes, differences = differences }
end

return run
