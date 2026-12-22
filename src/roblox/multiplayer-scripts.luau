--!strict

local Types = require "./place-types"

type Instance = Types.Instance
type Set = { [string]: boolean }
export type Options = {
	engine: Types.Engine,
	runtime: Types.SeatRuntime,
	role: "server" | "client",
	player: () -> Instance?,
	sources: { [Instance]: string },
}
export type Runner = {
	open: (containers: { string }) -> (),
	names: () -> { string },
	close: () -> (),
}

local SERVER_LEGACY: Set = { Workspace = true, ServerScriptService = true, Backpack = true }
local SERVER_CONTEXT: Set = {
	Workspace = true,
	ServerScriptService = true,
	Backpack = true,
	ReplicatedStorage = true,
	ReplicatedFirst = true,
	ServerStorage = true,
}
local CLIENT_LEGACY: Set =
	{ ReplicatedFirst = true, PlayerScripts = true, PlayerGui = true, Backpack = true, Character = true }
local CLIENT_CONTEXT: Set = {
	Workspace = true,
	ReplicatedStorage = true,
	ReplicatedFirst = true,
	PlayerScripts = true,
	PlayerGui = true,
	Backpack = true,
}
local PLAYER_CONTAINERS: Set = { PlayerScripts = true, PlayerGui = true, Backpack = true }

local function create(options: Options): Runner
	local engine, runtime = options.engine, options.runtime
	local environment = engine.environment
	local opened: Set = {}
	local started: { [Instance]: boolean } = {}
	setmetatable(started, { __mode = "ks" })
	local names: { string } = {}

	local function containerOf(object: Instance): { string }
		local found: { string } = {}
		local player = options.player()
		local character = if player then player.Character else nil
		local walk: Instance? = object
		while walk do
			local parent = environment.parentOf(walk)
			if walk == character then
				table.insert(found, "Character")
			elseif parent == engine.game then
				table.insert(found, walk.ClassName)
			elseif PLAYER_CONTAINERS[walk.ClassName] and parent ~= nil and parent.ClassName == "Player" then
				if options.role == "server" or parent == player then
					table.insert(found, walk.ClassName)
				end
				return found
			end
			walk = parent
		end
		return found
	end

	local function runnable(object: Instance): boolean
		if object.Enabled == false or object.Disabled == true or not object:IsDescendantOf(engine.game) then
			return false
		end
		local mode = if object.ClassName == "Script"
			then tostring(object.RunContext):match "([^%.]+)$" or "Legacy"
			else "Legacy"
		local allowed: Set
		if options.role == "server" then
			if object.ClassName ~= "Script" or mode == "Client" then
				return false
			end
			allowed = if mode == "Server" then SERVER_CONTEXT else SERVER_LEGACY
		elseif object.ClassName == "LocalScript" then
			allowed = CLIENT_LEGACY
		elseif object.ClassName == "Script" and mode == "Client" then
			allowed = CLIENT_CONTEXT
		else
			return false
		end
		for _, container in containerOf(object) do
			if allowed[container] and opened[container] then
				return true
			end
		end
		return false
	end

	local function start(object: Instance)
		if started[object] or not environment.isAlive(object) or not runnable(object) then
			return
		end
		started[object] = true
		table.insert(names, object:GetFullName())
		if runtime.runScript(object, options.role) == nil then
			engine.record("error", "place runtime has no source for " .. object:GetFullName(), "scripts")
		end
	end

	local function consider(object: Instance)
		if object.ClassName == "Script" or object.ClassName == "LocalScript" then
			if runnable(object) and not started[object] then
				environment.scheduler.defer(start, object)
			end
		end
	end

	local cloned = environment.onClone(function(source: Instance, copy: Instance)
		if options.sources[source] ~= nil then
			options.sources[copy] = options.sources[source]
		end
	end)
	local function stop(object: Instance)
		if started[object] then
			started[object] = nil
			runtime.stopScript(object)
		end
	end
	local function moved(object: Instance)
		if started[object] and not runnable(object) then
			if options.role == "server" or not object:IsDescendantOf(engine.game) then
				stop(object)
			else
				environment.scheduler.defer(function()
					if not runnable(object) then
						stop(object)
					end
				end)
			end
		end
		consider(object)
		for _, child in environment.childrenOf(object) do
			moved(child)
		end
	end
	local mutated = environment.onMutation(function(object, mutation, member)
		if mutation == "parent" then
			moved(object)
			return
		end
		if mutation ~= "destroy" and not (mutation == "property" and (member == "Enabled" or member == "Disabled")) then
			return
		end
		if object.ClassName ~= "Script" and object.ClassName ~= "LocalScript" then
			return
		end
		if mutation == "destroy" or object.Enabled == false or object.Disabled == true then
			stop(object)
		else
			consider(object)
		end
	end)

	return {
		open = function(containers: { string })
			for _, container in containers do
				opened[container] = true
			end
			for _, object in engine.game:GetDescendants() do
				if object.ClassName == "Script" or object.ClassName == "LocalScript" then
					start(object)
				end
			end
		end,
		names = function(): { string }
			return table.clone(names)
		end,
		close = function()
			cloned:Disconnect()
			mutated:Disconnect()
			for object in table.clone(started) do
				runtime.stopScript(object)
			end
			table.clear(started)
		end,
	}
end

return { create = create }
