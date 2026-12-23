--!strict
local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Types.Instance
export type Assemblies =
	{ of: (part: Instance) -> { Instance }, grounded: (part: Instance) -> boolean, close: () -> () }

local JOINTS = { "JointInstance", "WeldConstraint", "RigidConstraint" }
local ENDS: { [string]: boolean } =
	{ Part0 = true, Part1 = true, Attachment0 = true, Attachment1 = true, Enabled = true }

local function create(engine: Types.Engine): Assemblies
	local env, workspace = engine.environment, engine.service "Workspace"
	local assemblies: { [Instance]: { Instance } }, built = {}, false

	local function joint(object: Instance): boolean
		for _, className in JOINTS do
			if env.isA(object, className) then
				return true
			end
		end
		return false
	end
	local function part(object: Instance, member: string): Instance?
		local value = env.propertyOf(object, member)
		return if Environment.isInstance(value) then Environment.assertInstance(value) else nil
	end
	local function of(object: Instance): { Instance }
		if not built then
			built = true
			table.clear(assemblies)
			for _, obj in workspace:GetDescendants() do
				if not joint(obj) or obj.Enabled == false then
					continue
				end
				local rigid = env.isA(obj, "RigidConstraint")
				local first, second =
					part(obj, if rigid then "Attachment0" else "Part0"),
					part(obj, if rigid then "Attachment1" else "Part1")
				if rigid then
					first, second = if first then first.Parent else nil, if second then second.Parent else nil
				end
				if first and second then
					local left: { Instance }, right: { Instance } =
						assemblies[first] or { first }, assemblies[second] or { second }
					assemblies[first], assemblies[second] = left, right
					if left ~= right then
						for _, member in right do
							left[#left + 1], assemblies[member] = member, left
						end
					end
				end
			end
		end
		return assemblies[object] or { object }
	end
	local function matters(object: Instance): boolean
		if assemblies[object] ~= nil or joint(object) then
			return true
		end
		for _, child in env.childrenOf(object) do
			if matters(child) then
				return true
			end
		end
		return false
	end
	local connection = env.onMutation(function(object, mutation, member)
		if built and mutation == "parent" then
			built = not matters(object)
		elseif built and mutation == "property" and ENDS[member] then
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
