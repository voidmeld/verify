--!strict
local CharacterFakes = require "./character-fakes"
local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Options = { engine: Types.Engine, mark: () -> number, lead: (character: Instance, mark: number) -> () }
export type Characters = {
	spawn: (player: Instance) -> Instance,
	autoLoads: () -> boolean,
	dead: (player: Instance) -> boolean,
	close: () -> (),
}

local DEFAULT_RESPAWN_SECONDS = 5
local WEAK_K = { __mode = "ks" }

local function resets(object: Instance): boolean
	return not (object:IsA "LayerCollector" and object.ResetOnSpawn == false)
end
local function always(): boolean
	return true
end
local function clearInterface(playerGui: Instance, keeps: ((Instance) -> boolean)?)
	local children = playerGui:GetChildren()
	for index = #children, 1, -1 do
		local child = children[index]
		if resets(child) and not (keeps and keeps(child)) then
			child:Destroy()
		end
	end
end
local function watchHealth(engine: Types.Engine, died: (humanoid: Instance) -> ()): Environment.Connection
	local env, dead: { [Instance]: boolean } = engine.environment, {}
	setmetatable(dead, WEAK_K)
	return env.onMutation(function(object, mutation, member)
		if mutation ~= "property" or member ~= "Health" or object.ClassName ~= "Humanoid" then
			return
		end
		env.scheduler.defer(function()
			if not env.isAlive(object) then
				return
			end
			local health = object.Health
			assert(type(health) == "number", "Humanoid.Health must be a number")
			env.fire(object, "HealthChanged", health)
			if health <= 0 and not dead[object] then
				dead[object] = true
				env.fire(object, "Died")
				died(object)
			end
		end)
	end)
end

local function create(options: Options): Characters
	local engine, env = options.engine, options.engine.environment
	local players, starterPlayer = engine.service "Players", engine.service "StarterPlayer"
	local dressed: { [Instance]: boolean } = {}
	setmetatable(dressed, WEAK_K)
	local function autoLoads(): boolean
		return players.CharacterAutoLoads ~= false
	end
	local function copy(source: Instance?, target: Instance, wanted: (Instance) -> boolean)
		if source == nil then
			return
		end
		for _, child in source:GetChildren() do
			local made = if wanted(child) then child:Clone() else nil
			if made then
				made.Parent = target
			end
		end
	end
	local function spawn(player: Instance): Instance
		local mark: number? = nil
		local character = CharacterFakes.load(engine, player, {
			equip = function(character: Instance)
				local backpack = env.childWhichIsA(player, "Backpack")
				if backpack then
					backpack:ClearAllChildren()
					copy(engine.service "StarterPack", backpack, always)
					copy(env.childWhichIsA(player, "StarterGear"), backpack, always)
				end
				copy(starterPlayer:FindFirstChildOfClass "StarterCharacterScripts", character, function(child)
					return character:FindFirstChild(tostring(child.Name)) == nil
				end)
			end,
			dress = function()
				local playerGui = env.childWhichIsA(player, "PlayerGui")
				if playerGui == nil then
					return
				end
				local starter, first = engine.service "StarterGui", not dressed[player]
				dressed[player] = true
				if not first then
					if starter.ResetPlayerGuiOnSpawn == false then
						return
					end
					clearInterface(playerGui)
				end
				mark = options.mark()
				copy(starter, playerGui, if first then always else resets)
			end,
		})
		if mark then
			options.lead(character, mark)
		end
		return character
	end
	local health = watchHealth(engine, function(humanoid)
		if not autoLoads() then
			return
		end
		local character = humanoid.Parent
		for _, candidate in players:GetChildren() do
			if candidate.ClassName == "Player" and candidate.Character == character then
				local seconds = players.RespawnTime
				env.scheduler.delay(if type(seconds) == "number" then seconds else DEFAULT_RESPAWN_SECONDS, function()
					if candidate.Character == character then
						spawn(candidate)
					end
				end)
			end
		end
	end)
	return {
		spawn = spawn,
		autoLoads = autoLoads,
		dead = function(player: Instance): boolean
			local character = player.Character
			local humanoid = if character ~= nil
				then env.assertInstance(character):FindFirstChildOfClass "Humanoid"
				else nil
			local health = if humanoid then humanoid.Health else nil
			return type(health) == "number" and health <= 0
		end,
		close = function()
			health:Disconnect()
		end,
	}
end

return { create = create, clearInterface = clearInterface, watchHealth = watchHealth }
