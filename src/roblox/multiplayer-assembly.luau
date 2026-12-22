--!strict

local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Assemblies = {
	of: (part: Instance) -> { Instance },
	grounded: (part: Instance) -> boolean,
	close: () -> (),
}

local JOINTS = { "JointInstance", "WeldConstraint", "RigidConstraint" }
local ENDS: { [string]: boolean } =
	{ Part0 = true, Part1 = true, Attachment0 = true, Attachment1 = true, Enabled = true }

local function create(engine: Types.Engine): Assemblies
	local environment = engine.environment
	local workspace = engine.service "Workspace"
	local assemblies: { [Instance]: { Instance } } = {}
	local built = false

	local function joint(object: Instance): boolean
		for _, className in JOINTS do
			if environment.isA(object, className) then
				return true
			end
		end
		return false
	end

	local function part(object: Instance, member: string): Instance?
		local value = environment.propertyOf(object, member)
		return if Environment.isInstance(value) then Environment.assertInstance(value) else nil
	end

	local function build()
		built = true
		table.clear(assemblies)
		for _, object in workspace:GetDescendants() do
			if not joint(object) or object.Enabled == false then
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

	local function of(object: Instance): { Instance }
		if not built then
			build()
		end
		return assemblies[object] or { object }
	end

	local function matters(object: Instance): boolean
		if assemblies[object] ~= nil or joint(object) then
			return true
		end
		for _, child in environment.childrenOf(object) do
			if matters(child) then
				return true
			end
		end
		return false
	end

	local connection = environment.onMutation(function(object, mutation, member)
		if not built then
			return
		elseif mutation == "parent" then
			built = not matters(object)
		elseif mutation == "property" and ENDS[member] then
			built = not joint(object)
		end
	end)

	return {
		of = of,
		grounded = function(object: Instance): boolean
			for _, member in of(object) do
				if member.Anchored == true then
					return true
				end
			end
			return false
		end,
		close = function()
			connection:Disconnect()
			table.clear(assemblies)
		end,
	}
end

return { create = create }
