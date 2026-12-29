--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
local Index = require "./input-index"
type Instance = Environment.Instance

local MODIFIERS = { "PrimaryModifier", "SecondaryModifier" }
local CHECKED_PROPS = { "KeyCode", "Up", "Down", "Left", "Right", "Forward", "Backward" }
local MOUSE_MOVE_CODES: { [string]: boolean } =
	{ MouseDelta = true, MouseX = true, MouseY = true, MouseNoButton = true }

export type BoundAction = { action: Instance, context: Instance, binding: Instance }
local function codeName(v: unknown): string
	return (tostring(v):match "([^%.]+)$" or tostring(v))
end

local function attach(
	env: Environment.Environment,
	gui: Instance,
	reached: { [string]: true },
	none: unknown,
	unknownKey: unknown,
	unsupported: (string) -> never
)
	local function reject(bad: boolean, reason: string)
		if bad then
			unsupported(reason)
		end
	end
	local function root(): Instance
		return gui:FindFirstAncestorWhichIsA "DataModel" or gui
	end
	local function prio(e: BoundAction): number
		return Values.number(env.propertyOf(e.context, "Priority"))
	end
	local function modifiersHeld(b: Instance): boolean
		for _, p in MODIFIERS do
			local m = env.propertyOf(b, p)
			if m ~= nil and m ~= none and m ~= unknownKey and not reached[codeName(m)] then
				return false
			end
		end
		return true
	end
	local function query(
		code: string,
		kind: string,
		prop: string,
		isDevice: boolean,
		filter: { [string]: boolean }?
	): { BoundAction }
		local found: { BoundAction } = {}
		local prefix = if isDevice then code else "keyboard"
		for _, b in Index.under(env, root(), "InputBinding") do
			if codeName(env.propertyOf(b, prop)) ~= code or not modifiersHeld(b) then
				continue
			end
			if codeName(env.propertyOf(b, "Type")) ~= "Automatic" then
				if isDevice then
					continue
				end
				unsupported "keyboard InputBinding.Type metadata"
			end
			local parent = b.Parent
			reject(
				parent == nil or not parent:IsA "InputAction",
				prefix .. " InputBinding without a direct InputAction"
			)
			local action = Environment.assertInstance(parent)
			local owner = action:FindFirstAncestorWhichIsA "InputContext"
			reject(owner == nil, prefix .. " InputAction outside an InputContext")
			local ctx = Environment.assertInstance(owner)
			local active = env.propertyOf(action, "Enabled") == true and env.propertyOf(ctx, "Enabled") == true
			if isDevice and not active then
				continue
			end
			local actionType = codeName(env.propertyOf(action, "Type"))
			if actionType ~= kind then
				if isDevice then
					reject(
						filter ~= nil and not filter[actionType],
						code .. " InputBinding on an InputAction of Type " .. actionType
					)
				elseif not (filter and filter[actionType]) then
					unsupported("InputAction.Type other than " .. kind)
				end
				continue
			end
			found[#found + 1] = if active then { action = action, context = ctx, binding = b } else nil
		end
		table.sort(found, function(l, r)
			return prio(l) > prio(r)
		end)
		if not isDevice then
			return found
		end
		local delivered: { BoundAction }, sunk: number? = {}, nil
		for _, e in found do
			local p = prio(e)
			if sunk and p < sunk then
				break
			end
			delivered[#delivered + 1] = e
			sunk = if env.propertyOf(e.context, "Sink") == true then p else sunk
		end
		return delivered
	end
	return {
		modifiersHeld = modifiersHeld,
		pressButton = function(button: Instance, down: boolean)
			for _, b in Index.under(env, root(), "InputBinding") do
				if env.propertyOf(b, "UIButton") ~= button then
					continue
				end
				local action = b.Parent
				if action == nil or not action:IsA "InputAction" or env.propertyOf(action, "Enabled") ~= true then
					continue
				end
				local ctx = action:FindFirstAncestorWhichIsA "InputContext"
				if ctx ~= nil and env.propertyOf(ctx, "Enabled") ~= true then
					continue
				end
				reject(
					codeName(env.propertyOf(action, "Type")) ~= "Bool",
					"InputBinding.UIButton on a non-Bool InputAction"
				)
				env.method(action, "Fire")(action, down)
			end
		end,
		validate = function(source: "movement" | "button")
			for _, b in Index.under(env, root(), "InputBinding") do
				local bType = codeName(env.propertyOf(b, "Type"))
				if bType == "Scriptable" then
					continue
				end
				reject(bType ~= "Automatic", "InputBinding.Type metadata")
				local action = b.Parent
				reject(action == nil or not action:IsA "InputAction", "InputBinding without a direct InputAction")
				local inst = Environment.assertInstance(action)
				local en = env.propertyOf(inst, "Enabled")
				if en == false then
					continue
				end
				reject(en ~= true, "InputAction.Enabled metadata")
				local ctx = inst:FindFirstAncestorWhichIsA "InputContext"
				if ctx then
					reject(ctx:FindFirstAncestorWhichIsA "InputContext" ~= nil, "nested InputContext")
					local active = env.propertyOf(ctx, "Enabled")
					if active == false then
						continue
					end
					reject(active ~= true, "InputContext.Enabled metadata")
				end
				reject(env.propertyOf(b, "KeyCode") == nil, "InputBinding.KeyCode metadata")
				if source == "movement" then
					for _, prop in CHECKED_PROPS do
						reject(
							MOUSE_MOVE_CODES[codeName(env.propertyOf(b, prop))] == true,
							"InputBinding mouse movement"
						)
					end
				end
			end
		end,
		device = function(code: string, kind: string, known: { [string]: boolean }?): { BoundAction }
			return query(code, kind, "KeyCode", true, known)
		end,
		bound = function(code: string, kind: string?, prop: string?, skipped: { [string]: boolean }?): { BoundAction }
			return query(code, kind or "Bool", prop or "KeyCode", false, skipped)
		end,
	}
end

return { attach = attach, codeName = codeName }
