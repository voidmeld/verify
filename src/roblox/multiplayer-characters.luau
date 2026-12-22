--!strict

local CharacterFakes = require "./character-fakes"
local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Options = {
	engine: Types.Engine,
	mayRespawn: (player: Instance) -> boolean,
	dressed: (copies: { Instance }) -> (),
}
export type Characters = {
	spawn: (player: Instance) -> Instance,
	autoLoads: () -> boolean,
	dead: (player: Instance) -> boolean,
	close: () -> (),
}

local DEFAULT_RESPAWN_SECONDS = 5

local function resets(object: Instance): boolean
	return not (object:IsA "LayerCollector" and object.ResetOnSpawn == false)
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

	local dressed: { [Instance]: boolean } = {}
	setmetatable(dressed, { __mode = "ks" })

	local function copy(source: Instance?, target: Instance, wanted: (Instance) -> boolean): { Instance }
		local copies: { Instance } = {}
		local children: { Instance } = if source then source:GetChildren() else {}
		for _, child in children do
			local made = if wanted(child) then child:Clone() else nil
			if made then
				made.Parent = target
				table.insert(copies, made)
			end
		end
		return copies
	end

	local function every(): boolean
		return true
	end

	local function spawn(player: Instance): Instance
		return CharacterFakes.load(engine, player, {
			equip = function(character: Instance)
				local backpack = environment.childWhichIsA(player, "Backpack")
				if backpack then
					backpack:ClearAllChildren()
					copy(engine.service "StarterPack", backpack, every)
					copy(environment.childWhichIsA(player, "StarterGear"), backpack, every)
				end
				copy(starterPlayer:FindFirstChildOfClass "StarterCharacterScripts", character, function(child)
					return character:FindFirstChild(tostring(child.Name)) == nil
				end)
			end,
			dress = function()
				local playerGui = environment.childWhichIsA(player, "PlayerGui")
				if playerGui == nil then
					return
				end
				local starter = engine.service "StarterGui"
				local first = not dressed[player]
				dressed[player] = true
				if not first then
					if starter.ResetPlayerGuiOnSpawn == false then
						return
					end
					clearInterface(playerGui)
				end
				options.dressed(copy(starter, playerGui, if first then every else resets))
			end,
		})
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
		dead = function(player: Instance): boolean
			local character = player.Character
			local model = if character ~= nil then environment.assertInstance(character) else nil
			local humanoid = if model then model:FindFirstChildOfClass "Humanoid" else nil
			local health = if humanoid then humanoid.Health else nil
			return type(health) == "number" and health <= 0
		end,
		close = function()
			health:Disconnect()
		end,
	}
end

return { create = create, clearInterface = clearInterface, watchHealth = watchHealth }
