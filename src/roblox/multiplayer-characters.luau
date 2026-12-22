--!strict

local CharacterFakes = require "./character-fakes"
local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Options = {
	engine: Types.Engine,
	mayRespawn: (player: Instance) -> boolean,
}
export type Characters = {
	spawn: (player: Instance) -> Instance,
	autoLoads: () -> boolean,
	close: () -> (),
}

local DEFAULT_RESPAWN_SECONDS = 5

local function resets(object: Instance): boolean
	return not (object:IsA "LayerCollector" and object.ResetOnSpawn == false)
end

local function clearInterface(playerGui: Instance)
	for _, child in playerGui:GetChildren() do
		if resets(child) then
			child:Destroy()
		end
	end
end

local function copyInterface(engine: Types.Engine, playerGui: Instance, first: boolean)
	local starter = engine.service "StarterGui"
	local reset = starter.ResetPlayerGuiOnSpawn ~= false
	if not first and not reset then
		return
	end
	clearInterface(playerGui)
	for _, child in starter:GetChildren() do
		if first or resets(child) then
			local copy = child:Clone()
			if copy then
				copy.Parent = playerGui
			end
		end
	end
end

local function watchHealth(engine: Types.Engine, died: (humanoid: Instance) -> ()): Environment.Connection
	local environment = engine.environment
	local dead: { [Instance]: boolean } = {}
	setmetatable(dead, { __mode = "ks" })
	return environment.onMutation(function(object, mutation, member)
		if mutation ~= "property" or member ~= "Health" or object.ClassName ~= "Humanoid" then
			return
		end
		environment.scheduler.defer(function()
			if not environment.isAlive(object) then
				return
			end
			local health = object.Health
			assert(type(health) == "number", "Humanoid.Health must be a number")
			environment.fire(object, "HealthChanged", health)
			if health <= 0 and not dead[object] then
				dead[object] = true
				environment.fire(object, "Died")
				died(object)
			end
		end)
	end)
end

local function create(options: Options): Characters
	local engine = options.engine
	local environment = engine.environment
	local players = engine.service "Players"
	local starterPlayer = engine.service "StarterPlayer"

	local function autoLoads(): boolean
		return players.CharacterAutoLoads ~= false
	end

	local function spawn(player: Instance): Instance
		local playerGui = environment.childWhichIsA(player, "PlayerGui")
		if playerGui and engine.service("StarterGui").ResetPlayerGuiOnSpawn ~= false then
			clearInterface(playerGui)
		end
		local backpack = environment.childWhichIsA(player, "Backpack")
		if backpack then
			backpack:ClearAllChildren()
		end
		local character = CharacterFakes.load(engine, player)
		local scripts = starterPlayer:FindFirstChild "StarterCharacterScripts"
		if scripts then
			for _, child in scripts:GetChildren() do
				if character:FindFirstChild(tostring(child.Name)) == nil then
					local copy = child:Clone()
					if copy then
						copy.Parent = character
					end
				end
			end
		end
		if backpack then
			for _, container in { engine.service "StarterPack", environment.childWhichIsA(player, "StarterGear") } do
				if container then
					for _, child in container:GetChildren() do
						local copy = child:Clone()
						if copy then
							copy.Parent = backpack
						end
					end
				end
			end
		end
		return character
	end

	local health = watchHealth(engine, function(humanoid)
		local character = humanoid.Parent
		local player: Instance? = nil
		for _, candidate in players:GetChildren() do
			if candidate.ClassName == "Player" and candidate.Character == character then
				player = candidate
			end
		end
		if player == nil or not autoLoads() then
			return
		end
		local owner = player
		local seconds = players.RespawnTime
		environment.scheduler.delay(if type(seconds) == "number" then seconds else DEFAULT_RESPAWN_SECONDS, function()
			if options.mayRespawn(owner) and owner.Character == character then
				spawn(owner)
			end
		end)
	end)

	return {
		spawn = spawn,
		autoLoads = autoLoads,
		close = function()
			health:Disconnect()
		end,
	}
end

return { create = create, copyInterface = copyInterface, watchHealth = watchHealth }
