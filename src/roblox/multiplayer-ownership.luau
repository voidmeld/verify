--!strict

local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Owner = Instance | "server" | "automatic"
export type Ownership = {
	ownerOf: (part: Instance) -> Owner,
	carriedBy: (object: Instance) -> Instance?,
	close: () -> (),
}

local JOINTS = { "JointInstance", "WeldConstraint", "RigidConstraint" }

local function create(engine: Types.Engine): Ownership
	local environment = engine.environment
	local workspace, players = engine.service "Workspace", engine.service "Players"
	local assigned: { [Instance]: Instance | "server" } = {}
	setmetatable(assigned, { __mode = "ks" })
	local assemblies: { [Instance]: { Instance } } = {}
	local built = false

	local function joined(object: Instance): boolean
		for _, className in JOINTS do
			if environment.isA(object, className) then
				return true
			end
		end
		return false
	end

	local function part(joint: Instance, member: string): Instance?
		local value = environment.propertyOf(joint, member)
		return if Environment.isInstance(value) then Environment.assertInstance(value) else nil
	end

	local function build()
		if built then
			return
		end
		built = true
		table.clear(assemblies)
		for _, object in workspace:GetDescendants() do
			if not joined(object) or object.Enabled == false then
				continue
			end
			local rigid = environment.isA(object, "RigidConstraint")
			local first = part(object, if rigid then "Attachment0" else "Part0")
			local second = part(object, if rigid then "Attachment1" else "Part1")
			if rigid then
				first, second = if first then first.Parent else nil, if second then second.Parent else nil
			end
			if first == nil or second == nil then
				continue
			end
			local one, two = assert(first), assert(second)
			local left: { Instance } = assemblies[one] or { one }
			local right: { Instance } = assemblies[two] or { two }
			assemblies[one], assemblies[two] = left, right
			if left ~= right then
				for _, member in right do
					table.insert(left, member)
					assemblies[member] = left
				end
			end
		end
	end

	local function assemblyOf(object: Instance): { Instance }
		build()
		return assemblies[object] or { object }
	end

	local function carriedBy(object: Instance): Instance?
		for _, player in players:GetChildren() do
			if player.ClassName ~= "Player" then
				continue
			end
			local character = player.Character
			if character ~= nil then
				local model = environment.assertInstance(character)
				if object == model or object:IsDescendantOf(model) then
					return player
				end
			end
			local backpack = environment.childWhichIsA(player, "Backpack")
			if backpack and object:IsDescendantOf(backpack) then
				return player
			end
		end
		return nil
	end

	local function grounded(members: { Instance }): boolean
		for _, member in members do
			if member.Anchored == true then
				return true
			end
		end
		return false
	end

	local function ownerOf(object: Instance): Owner
		local members = assemblyOf(object)
		if grounded(members) then
			return "server"
		end
		for _, member in members do
			local owner = assigned[member]
			if owner then
				return owner
			end
		end
		for _, member in members do
			local player = carriedBy(member)
			if player then
				return player
			end
		end
		return "automatic"
	end

	local function requireOwnable(object: Instance)
		if not object:IsDescendantOf(workspace) then
			error("Can only call Network Ownership API for a part that is descendent of Workspace", 0)
		end
		if grounded(assemblyOf(object)) then
			error("Network Ownership API cannot be called on Anchored parts or parts welded to Anchored parts.", 0)
		end
	end

	environment.fake("BasePart.SetNetworkOwner", function(object: Instance, player: unknown)
		requireOwnable(object)
		local owner: Instance | "server" = "server"
		if player ~= nil then
			assert(Environment.isInstance(player), "SetNetworkOwner requires a Player or nil")
			local instance = Environment.assertInstance(player)
			assert(instance.ClassName == "Player", "SetNetworkOwner requires a Player or nil")
			owner = instance
		end
		for _, member in assemblyOf(object) do
			assigned[member] = owner
		end
	end)
	environment.fake("BasePart.SetNetworkOwnershipAuto", function(object: Instance)
		requireOwnable(object)
		for _, member in assemblyOf(object) do
			assigned[member] = nil
		end
	end)
	environment.fake("BasePart.GetNetworkOwner", function(object: Instance): Instance?
		requireOwnable(object)
		local owner = ownerOf(object)
		if owner == "automatic" then
			error(
				("unsupported_replication: the automatic network owner of %s depends on physics, which is not simulated"):format(
					object:GetFullName()
				),
				0
			)
		end
		return if owner == "server" then nil else owner
	end)

	local connection = environment.onMutation(function(_object, mutation, member)
		if
			mutation == "parent"
			or mutation == "property"
				and (member == "Part0" or member == "Part1" or member == "Attachment0" or member == "Attachment1" or member == "Enabled")
		then
			built = false
		end
	end)
	return {
		ownerOf = ownerOf,
		carriedBy = carriedBy,
		close = function()
			connection:Disconnect()
			table.clear(assemblies)
		end,
	}
end

return { create = create }
