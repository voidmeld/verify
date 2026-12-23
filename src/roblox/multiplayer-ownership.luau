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

local WEAK_K = { __mode = "ks" }

local function create(engine: Types.Engine): Ownership
	local env, workspace, players = engine.environment, engine.service "Workspace", engine.service "Players"
	local assemblies, assigned: { [Instance]: Instance | "server" } = Assembly.create(engine), {}
	setmetatable(assigned, WEAK_K)

	local function carriedBy(object: Instance): Instance?
		for _, player in players:GetChildren() do
			if player.ClassName ~= "Player" then
				continue
			end
			local character = player.Character
			if character ~= nil then
				local model = env.assertInstance(character)
				if object == model or object:IsDescendantOf(model) then
					return player
				end
			end
			local backpack = env.childWhichIsA(player, "Backpack")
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
			if owner == "server" or owner ~= nil and env.parentOf(owner) == players then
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
		elseif assemblies.grounded(object) then
			error("Network Ownership API cannot be called on Anchored parts or parts welded to Anchored parts.", 0)
		end
	end

	env.fake("BasePart.SetNetworkOwner", function(object: Instance, player: unknown)
		requireOwnable(object)
		local owner: Instance | "server" = "server"
		if player ~= nil then
			assert(Environment.isInstance(player), "SetNetworkOwner requires a Player or nil")
			local inst = Environment.assertInstance(player)
			assert(inst.ClassName == "Player", "SetNetworkOwner requires a Player or nil")
			owner = inst
		end
		for _, member in assemblies.of(object) do
			assigned[member] = owner
		end
	end)
	env.fake("BasePart.SetNetworkOwnershipAuto", function(object: Instance)
		requireOwnable(object)
		for _, member in assemblies.of(object) do
			assigned[member] = nil
		end
	end)
	env.fake("BasePart.GetNetworkOwner", function(object: Instance): Instance?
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
	return { ownerOf = ownerOf, carriedBy = carriedBy, close = assemblies.close }
end

return { create = create }
