--!strict

local Assembly = require "./multiplayer-assembly"
local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Owner = Instance | "server" | "automatic"
export type Ownership = {
	ownerOf: (part: Instance) -> Owner,
	carriedBy: (object: Instance) -> Instance?,
	close: () -> (),
}

local function create(engine: Types.Engine): Ownership
	local environment = engine.environment
	local workspace, players = engine.service "Workspace", engine.service "Players"
	local assemblies = Assembly.create(engine)
	local assigned: { [Instance]: Instance | "server" } = {}
	setmetatable(assigned, { __mode = "ks" })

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

	local function ownerOf(object: Instance): Owner
		local members = assemblies.of(object)
		if assemblies.grounded(object) then
			return "server"
		end
		for _, member in members do
			local owner = assigned[member]
			if owner == "server" or owner ~= nil and environment.parentOf(owner) == players then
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
		if assemblies.grounded(object) then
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
		for _, member in assemblies.of(object) do
			assigned[member] = owner
		end
	end)
	environment.fake("BasePart.SetNetworkOwnershipAuto", function(object: Instance)
		requireOwnable(object)
		for _, member in assemblies.of(object) do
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

	return {
		ownerOf = ownerOf,
		carriedBy = carriedBy,
		close = assemblies.close,
	}
end

return { create = create }
