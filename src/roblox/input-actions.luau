--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
type Instance = Environment.Instance
local Index = require "./input-index"
local MODIFIERS = { "PrimaryModifier", "SecondaryModifier" }
export type BoundAction = { action: Instance, context: Instance, binding: Instance }
local function codeName(value: unknown): string
	return (tostring(value):match "([^%.]+)$" or tostring(value))
end
local function attach(
	env: Environment.Environment,
	gui: Instance,
	reached: { [string]: true },
	none: unknown,
	unknownKey: unknown,
	unsupported: (string) -> never
)
	local function pressButtonBindings(button: Instance, down: boolean)
		local root = gui:FindFirstAncestorWhichIsA "DataModel" or gui
		for _, binding in Index.under(env, root, "InputBinding") do
			if env.propertyOf(binding, "UIButton") ~= button then
				continue
			end
			local action = binding.Parent
			if action == nil or not action:IsA "InputAction" then
				continue
			end
			if env.propertyOf(action, "Enabled") ~= true then
				continue
			end
			local context = action:FindFirstAncestorWhichIsA "InputContext"
			if context ~= nil and env.propertyOf(context, "Enabled") ~= true then
				continue
			end
			if tostring(env.propertyOf(action, "Type")):match "([^%.]+)$" ~= "Bool" then
				unsupported "InputBinding.UIButton on a non-Bool InputAction"
			end
			env.method(action, "Fire")(action, down)
		end
	end
	local function validateBindings(source: "movement" | "button"): ()
		local root = gui:FindFirstAncestorWhichIsA "DataModel" or gui
		for _, binding in Index.under(env, root, "InputBinding") do
			local bindingType = tostring(env.propertyOf(binding, "Type")):match "([^%.]+)$"
			if bindingType == "Scriptable" then
				continue
			end
			if bindingType ~= "Automatic" then
				unsupported "InputBinding.Type metadata"
			end
			local action = binding.Parent
			if action == nil or not action:IsA "InputAction" then
				unsupported "InputBinding without a direct InputAction"
				return
			end
			local enabled = env.propertyOf(action, "Enabled")
			if enabled == false then
				continue
			end
			if enabled ~= true then
				unsupported "InputAction.Enabled metadata"
			end
			local context = action:FindFirstAncestorWhichIsA "InputContext"
			if context then
				if context:FindFirstAncestorWhichIsA "InputContext" then
					unsupported "nested InputContext"
				end
				local active = env.propertyOf(context, "Enabled")
				if active == false then
					continue
				end
				if active ~= true then
					unsupported "InputContext.Enabled metadata"
				end
			end
			if env.propertyOf(binding, "KeyCode") == nil then
				unsupported "InputBinding.KeyCode metadata"
			end
			for _, property in { "KeyCode", "Up", "Down", "Left", "Right", "Forward", "Backward" } do
				local code = tostring(env.propertyOf(binding, property)):match "([^%.]+)$"
				if
					source == "movement"
					and (code == "MouseDelta" or code == "MouseX" or code == "MouseY" or code == "MouseNoButton")
				then
					unsupported "InputBinding mouse movement"
				end
			end
		end
	end
	local function modifiersHeld(binding: Instance): boolean
		for _, property in MODIFIERS do
			local modifier = env.propertyOf(binding, property)
			if modifier ~= nil and modifier ~= none and modifier ~= unknownKey and not reached[codeName(modifier)] then
				return false
			end
		end
		return true
	end
	local function priorityOf(entry: BoundAction): number
		return Values.number(env.propertyOf(entry.context, "Priority"))
	end
	local function deviceActions(code: string, kind: string, known: { [string]: boolean }?): { BoundAction }
		local root = gui:FindFirstAncestorWhichIsA "DataModel" or gui
		local found: { BoundAction } = {}
		for _, binding in Index.under(env, root, "InputBinding") do
			if codeName(env.propertyOf(binding, "KeyCode")) ~= code then
				continue
			end
			if codeName(env.propertyOf(binding, "Type")) ~= "Automatic" or not modifiersHeld(binding) then
				continue
			end
			local parent = binding.Parent
			if parent == nil or not parent:IsA "InputAction" then
				unsupported(code .. " InputBinding without a direct InputAction")
			end
			local action = Environment.assertInstance(parent)
			local owner = action:FindFirstAncestorWhichIsA "InputContext"
			if owner == nil then
				unsupported(code .. " InputAction outside an InputContext")
			end
			local context = Environment.assertInstance(owner)
			if env.propertyOf(action, "Enabled") ~= true or env.propertyOf(context, "Enabled") ~= true then
				continue
			end
			local actionType = codeName(env.propertyOf(action, "Type"))
			if actionType ~= kind then
				if known and not known[actionType] then
					unsupported(code .. " InputBinding on an InputAction of Type " .. actionType)
				end
				continue
			end
			table.insert(found, { action = action, context = context, binding = binding })
		end
		table.sort(found, function(left, right)
			return priorityOf(left) > priorityOf(right)
		end)
		local delivered: { BoundAction } = {}
		local sunk: number? = nil
		for _, entry in found do
			local priority = priorityOf(entry)
			if sunk and priority < sunk then
				break
			end
			table.insert(delivered, entry)
			if env.propertyOf(entry.context, "Sink") == true then
				sunk = priority
			end
		end
		return delivered
	end
	local function boundActions(
		code: string,
		kind: string?,
		property: string?,
		skipped: { [string]: boolean }?
	): { BoundAction }
		local root = gui:FindFirstAncestorWhichIsA "DataModel" or gui
		local found: { BoundAction } = {}
		for _, binding in Index.under(env, root, "InputBinding") do
			if codeName(env.propertyOf(binding, property or "KeyCode")) ~= code then
				continue
			end
			if not modifiersHeld(binding) then
				continue
			end
			if codeName(env.propertyOf(binding, "Type")) ~= "Automatic" then
				unsupported "keyboard InputBinding.Type metadata"
			end
			local action = binding.Parent
			if action == nil or not action:IsA "InputAction" then
				unsupported "keyboard InputBinding without a direct InputAction"
			end
			local owner = Environment.assertInstance(action):FindFirstAncestorWhichIsA "InputContext"
			if owner == nil then
				unsupported "keyboard InputAction outside an InputContext"
			end
			local context = Environment.assertInstance(owner)
			local actionType = codeName(env.propertyOf(Environment.assertInstance(action), "Type"))
			if actionType ~= (kind or "Bool") then
				if skipped and skipped[actionType] then
					continue
				end
				unsupported("InputAction.Type other than " .. (kind or "Bool"))
			end
			if
				env.propertyOf(Environment.assertInstance(action), "Enabled") == true
				and env.propertyOf(context, "Enabled") == true
			then
				table.insert(
					found,
					{ action = Environment.assertInstance(action), context = context, binding = binding }
				)
			end
		end
		table.sort(found, function(left, right)
			return Values.number(env.propertyOf(left.context, "Priority"))
				> Values.number(env.propertyOf(right.context, "Priority"))
		end)
		return found
	end
	return {
		pressButton = pressButtonBindings,
		validate = validateBindings,
		device = deviceActions,
		bound = boundActions,
	}
end
return { attach = attach, codeName = codeName, modifiers = MODIFIERS }
