--!strict
local Environment = require "./environment"
local Types = require "./place-types"
local Frames = require "./datatypes/cframe"
local Datatypes = require "./datatypes"
local Enums = require "./datatypes/enum"

type Inst = Types.Instance
export type Stages = { equip: (character: Inst) -> (), dress: () -> () }

local PARTS = { "HumanoidRootPart", "Head" }
local JOINT_KEYS = { "Part0", "Part1" }

local function retire(env: Environment.Environment, char: Inst)
	env.scheduler.delay(1, function()
		if env.isAlive(char) then
			char:Destroy()
		end
	end)
end

local function load(engine: Types.Engine, player: Inst, stages: Stages?): Inst
	assert(
		player:IsA "Player" and player.Parent == engine.service "Players",
		"character loading requires a connected player"
	)
	local env, prev = engine.environment, player.Character
	local old = if prev ~= nil then env.assertInstance(prev) else nil
	if old then
		env.fire(player, "CharacterRemoving", old)
		if env.isAlive(old) then
			old.Parent = nil
		end
	end
	local tpl = engine.service("StarterPlayer"):FindFirstChild "StarterCharacter"
	local char: Inst
	if tpl ~= nil then
		assert(tpl:IsA "Model", "StarterCharacter must be a Model")
		char = assert(tpl:Clone(), "StarterCharacter must be archivable")
	else
		char = engine.newInstance "Model"
		for _, name in PARTS do
			local part = engine.newInstance "Part"
			part.Name, part.Parent = name, char
		end
		local hum = engine.newInstance "Humanoid"
		hum.Parent, engine.newInstance("Animator").Parent = char, hum
	end
	char.Name = player.Name
	local root = assert(char:FindFirstChild "HumanoidRootPart", "character requires HumanoidRootPart")
	assert(root:IsA "BasePart", "character root must be a BasePart")
	char.PrimaryPart = root
	if stages then
		stages.equip(char)
	end
	env.poke(player, "Character", char)
	env.fire(player, "CharacterAdded", char)
	env.fire(player, "CharacterAppearanceLoaded", char)
	if stages then
		stages.dress()
	end
	char.Parent = engine.service "Workspace"
	if old then
		retire(env, old)
	end
	if player.RespawnLocation ~= nil then
		local loc = env.assertInstance(player.RespawnLocation)
		assert(loc:IsA "SpawnLocation", "RespawnLocation must be a SpawnLocation")
		env.method(char, "PivotTo")(char, Frames.expect(loc.CFrame, 2) * engine.datatypes.CFrame.new(0, 3, 0))
	end
	return char
end

local function replace(engine: Types.Engine, hum: Inst, bodyPart: unknown, repl: Inst): boolean
	assert(Enums.isItem(bodyPart) and Datatypes.enumType(bodyPart) == "BodyPartR15", "body part must be a BodyPartR15")
	assert(repl:IsA "BasePart", "replacement must be a BasePart")
	local name, char = Enums.itemValue(bodyPart).Name, hum.Parent
	if name == "Unknown" or char == nil or not char:IsA "Model" then
		return false
	end
	local prev = char:FindFirstChild(name)
	if prev == nil or not prev:IsA "BasePart" then
		return false
	end
	assert(repl.Name == name, "replacement name must match the body part")
	local env = engine.environment
	env.poke(repl, "CFrame", prev.CFrame)
	for _, node in char:GetDescendants() do
		if node:IsA "JointInstance" or node:IsA "WeldConstraint" then
			for _, key in JOINT_KEYS do
				if env.propertyOf(node, key) == prev then
					env.poke(node, key, repl)
				end
			end
		end
	end
	if char.PrimaryPart == prev then
		char.PrimaryPart = repl
	end
	repl.Parent = char
	prev:Destroy()
	return true
end

return { load = load, replace = replace, retire = retire }
