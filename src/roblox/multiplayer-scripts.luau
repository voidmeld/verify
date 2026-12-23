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
export type Runner = { open: (containers: { string }) -> (), names: () -> { string }, close: () -> () }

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
local WEAK_K = { __mode = "ks" }

local function create(options: Options): Runner
	local engine, runtime, env = options.engine, options.runtime, options.engine.environment
	local opened: Set, started: { [Instance]: boolean }, names: { string } = {}, {}, {}
	setmetatable(started, WEAK_K)

	local function runnable(object: Instance): boolean
		if object.Enabled == false or object.Disabled == true or not object:IsDescendantOf(engine.game) then
			return false
		end
		local cls = object.ClassName
		local mode = if cls == "Script" then tostring(object.RunContext):match "([^%.]+)$" or "Legacy" else "Legacy"
		local allowed: Set? = if options.role == "server"
			then if cls == "Script" and mode ~= "Client"
				then if mode == "Server" then SERVER_CONTEXT else SERVER_LEGACY
				else nil
			elseif cls == "LocalScript" then CLIENT_LEGACY
			elseif cls == "Script" and mode == "Client" then CLIENT_CONTEXT
			else nil
		if allowed == nil then
			return false
		end
		local player = options.player()
		local character, walk: Instance? = if player then player.Character else nil, object
		while walk do
			local parent = env.parentOf(walk)
			if walk == character and allowed.Character and opened.Character then
				return true
			elseif parent == engine.game and allowed[walk.ClassName] and opened[walk.ClassName] then
				return true
			elseif PLAYER_CONTAINERS[walk.ClassName] and parent ~= nil and parent.ClassName == "Player" then
				return (options.role == "server" or parent == player)
					and allowed[walk.ClassName] == true
					and opened[walk.ClassName] == true
			end
			walk = parent
		end
		return false
	end
	local function start(object: Instance)
		if started[object] or not env.isAlive(object) or not runnable(object) then
			return
		end
		started[object], names[#names + 1] = true, object:GetFullName()
		if runtime.runScript(object, options.role) == nil then
			engine.record("error", "place runtime has no source for " .. object:GetFullName(), "scripts")
		end
	end
	local function consider(object: Instance)
		if
			(object.ClassName == "Script" or object.ClassName == "LocalScript")
			and not started[object]
			and runnable(object)
		then
			env.scheduler.defer(start, object)
		end
	end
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
				env.scheduler.defer(function()
					if not runnable(object) then
						stop(object)
					end
				end)
			end
		end
		consider(object)
		for _, child in env.childrenOf(object) do
			moved(child)
		end
	end
	local cloned = env.onClone(function(source: Instance, copy: Instance)
		if options.sources[source] ~= nil then
			options.sources[copy] = options.sources[source]
		end
	end)
	local mutated = env.onMutation(function(object, mutation, member)
		if mutation == "parent" then
			moved(object)
		elseif
			(mutation == "destroy" or mutation == "property" and (member == "Enabled" or member == "Disabled"))
			and (object.ClassName == "Script" or object.ClassName == "LocalScript")
		then
			(if mutation == "destroy" or object.Enabled == false or object.Disabled == true then stop else consider)(
				object
			)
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
