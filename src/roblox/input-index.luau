--!strict

local Types = require "./environment-types"

type Instance = Types.Instance
type Set = { [Instance]: boolean }
type Index = { InputBinding: Set, GuiObject: Set }
local WEAK = { __mode = "ks" }
local indices: { [Types.Environment]: Index } = setmetatable({}, WEAK)

local function attach(env: Types.Environment)
	local index: Index = { InputBinding = setmetatable({}, WEAK), GuiObject = setmetatable({}, WEAK) }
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
	for item in if class == "InputBinding" then index.InputBinding else index.GuiObject do
		if env.descendantOrderOf(root, item) ~= nil then
			table.insert(result, item)
		end
	end
	if #result > 1 then
		local paths: { [Instance]: { number } } = {}
		for _, item in result do
			local path, node: Instance = {}, item
			while node ~= root do
				local parent = assert(env.parentOf(node))
				table.insert(path, assert(env.descendantOrderOf(parent, node)))
				node = parent
			end
			paths[item] = path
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
