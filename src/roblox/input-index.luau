--!strict

local Types = require "./environment-types"

type Instance = Types.Instance
type Set = { [Instance]: boolean }
type Index = { InputBinding: Set, GuiObject: Set }
local indices: { [Types.Environment]: Index } = setmetatable({}, { __mode = "ks" })

local function attach(env: Types.Environment)
	local index: Index =
		{ InputBinding = setmetatable({}, { __mode = "ks" }), GuiObject = setmetatable({}, { __mode = "ks" }) }
	indices[env] = index
	env.onCreate(function(object)
		if env.isA(object, "InputBinding") then
			index.InputBinding[env.assertInstance(object)] = true
		elseif env.isA(object, "GuiObject") then
			index.GuiObject[env.assertInstance(object)] = true
		end
	end)
end

local function under(env: Types.Environment, root: Instance, class: "InputBinding" | "GuiObject"): { Instance }
	local result: { Instance } = {}
	local index = indices[env]
	if index == nil then
		for _, object in root:GetDescendants() do
			if object:IsA(class) then
				table.insert(result, object)
			end
		end
		return result
	end
	local members = if class == "InputBinding" then index.InputBinding else index.GuiObject
	for binding in members do
		if env.descendantOrderOf(root, binding) ~= nil then
			table.insert(result, binding)
		end
	end
	if #result > 1 then
		local paths: { [Instance]: { number } } = {}
		for _, binding in result do
			local path: { number } = {}
			local node = binding
			while node ~= root do
				local parent = assert(env.parentOf(node))
				table.insert(path, assert(env.descendantOrderOf(parent, node)))
				node = parent
			end
			paths[binding] = path
		end
		table.sort(result, function(a, b)
			local left, right = paths[a], paths[b]
			for depth = 0, math.min(#left, #right) - 1 do
				local x, y = left[#left - depth], right[#right - depth]
				if x ~= y then
					return x < y
				end
			end
			return #left < #right
		end)
	end
	return result
end

return { attach = attach, under = under }
