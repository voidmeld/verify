--!strict

local Environment = require "./environment"
local Types = require "./place-types"
local Frames = require "./datatypes/cframe"
local Datatypes = require "./datatypes"
local Enums = require "./datatypes/enum"
type Instance = Types.Instance

local DESTROYED_AFTER_SECONDS = 1

export type Stages = { equip: (character: Instance) -> (), dress: () -> () }

local function retire(environment: Environment.Environment, character: Instance)
	environment.scheduler.delay(DESTROYED_AFTER_SECONDS, function()
		if environment.isAlive(character) then
			character:Destroy()
		end
	end)
end

local function load(engine: Types.Engine, player: Instance, stages: Stages?): Instance
	assert(
		player:IsA "Player" and player.Parent == engine.service "Players",
		"character loading requires a connected player"
	)
	local environment = engine.environment
	local previous = player.Character
	local old = if previous ~= nil then environment.assertInstance(previous) else nil
	if old then
		environment.fire(player, "CharacterRemoving", old)
		if environment.isAlive(old) then
			old.Parent = nil
		end
	end
	local template = engine.service("StarterPlayer"):FindFirstChild "StarterCharacter"
	local character: Instance
	if template ~= nil then
		assert(template:IsA "Model", "StarterCharacter must be a Model")
		character = assert(template:Clone(), "StarterCharacter must be archivable")
	else
		character = engine.newInstance "Model"
		for _, name in { "HumanoidRootPart", "Head" } do
			local part = engine.newInstance "Part"
			part.Name, part.Parent = name, character
		end
		local humanoid = engine.newInstance "Humanoid"
		humanoid.Parent = character
		local animator = engine.newInstance "Animator"
		animator.Parent = humanoid
	end
	character.Name = player.Name
	local root = assert(character:FindFirstChild "HumanoidRootPart", "character requires HumanoidRootPart")
	assert(root:IsA "BasePart", "character root must be a BasePart")
	character.PrimaryPart = root
	if stages then
		stages.equip(character)
	end
	environment.poke(player, "Character", character)
	environment.fire(player, "CharacterAdded", character)
	environment.fire(player, "CharacterAppearanceLoaded", character)
	if stages then
		stages.dress()
	end
	character.Parent = engine.service "Workspace"
	if old then
		retire(environment, old)
	end
	local spawn = player.RespawnLocation
	if spawn ~= nil then
		local location = environment.assertInstance(spawn)
		assert(location:IsA "SpawnLocation", "RespawnLocation must be a SpawnLocation")
		environment.method(character, "PivotTo")(
			character,
			Frames.expect(location.CFrame, 2) * engine.datatypes.CFrame.new(0, 3, 0)
		)
	end
	return character
end

local function replace(engine: Types.Engine, humanoid: Instance, bodyPart: unknown, replacement: Instance): boolean
	assert(Enums.isItem(bodyPart) and Datatypes.enumType(bodyPart) == "BodyPartR15", "body part must be a BodyPartR15")
	assert(replacement:IsA "BasePart", "replacement must be a BasePart")
	local name = Enums.itemValue(bodyPart).Name
	if name == "Unknown" then
		return false
	end
	local character = humanoid.Parent
	if character == nil or not character:IsA "Model" then
		return false
	end
	local previous = character:FindFirstChild(name)
	if previous == nil or not previous:IsA "BasePart" then
		return false
	end
	assert(replacement.Name == name, "replacement name must match the body part")
	local environment = engine.environment
	environment.poke(replacement, "CFrame", previous.CFrame)
	for _, node in character:GetDescendants() do
		if node:IsA "JointInstance" or node:IsA "WeldConstraint" then
			for _, key in { "Part0", "Part1" } do
				if environment.propertyOf(node, key) == previous then
					environment.poke(node, key, replacement)
				end
			end
		end
	end
	if character.PrimaryPart == previous then
		character.PrimaryPart = replacement
	end
	replacement.Parent = character
	previous:Destroy()
	return true
end

return { load = load, replace = replace, retire = retire }
