--!strict

local Environment = require "./environment-types"
local Datatypes = require "./datatypes"

type Instance = Environment.Instance
type State = { kind: string, value: unknown }
export type Controller = {
	changed: (Instance, string, boolean) -> (),
	destroying: (Instance) -> (),
	released: (Instance) -> (),
}

local WEAK_K, WEAK_KV = { __mode = "ks" }, { __mode = "kvs" }
local WATCHED: { [string]: boolean } =
	{ Parent = true, Type = true, Enabled = true, KeyCode = true, UIButton = true, PreferredInput = true }
local DEFAULTS: { [string]: unknown } = {
	Bool = false,
	Direction1D = 0,
	Direction2D = Datatypes.Vector2.zero,
	Direction3D = Datatypes.Vector3.zero,
	ViewportPosition = Datatypes.Vector2.zero,
}
local TYPES: { [string]: string } = {
	Bool = "boolean",
	Direction1D = "number",
	Direction2D = "Vector2",
	Direction3D = "Vector3",
	ViewportPosition = "Vector2",
}

local function tail(v: unknown): string
	return tostring(v):match "([^%.]+)$" or ""
end
local function eachMatch<V>(object: Instance, set: { [Instance]: V }, fn: (Instance) -> ())
	for _, d in object:GetDescendants() do
		if set[d] ~= nil then
			fn(d)
		end
	end
end

local function attach(env: Environment.Environment)
	local states: { [Instance]: State } = setmetatable({}, WEAK_K)
	local actions: { [Instance]: boolean } = setmetatable({}, WEAK_K)
	local owners: { [Instance]: Instance } = setmetatable({}, WEAK_KV)
	local destroying: { [Instance]: boolean } = setmetatable({}, WEAK_K)
	local function preferred(action: Instance)
		if destroying[action] then
			return
		end
		actions[action] = true
		local root = action:FindFirstAncestorWhichIsA "DataModel"
		if root == nil then
			return
		end
		local input = root:FindFirstChildOfClass "UserInputService"
		local dev, chosen: Instance? = if input then tail(env.propertyOf(input, "PreferredInput")) else nil, nil
		for _, b in action:GetChildren() do
			if not b:IsA "InputBinding" then
				continue
			end
			owners[b] = action
			local c = tail(env.propertyOf(b, "KeyCode"))
			c = if c == "" then "None" else c
			local gp = c:match "^Button" ~= nil or c:match "^DPad" ~= nil or c:match "^Thumbstick" ~= nil
			if
				dev == "Touch" and env.propertyOf(b, "UIButton") ~= nil
				or dev == "Gamepad" and gp
				or (dev == nil or dev == "KeyboardAndMouse") and not gp and c ~= "None" and c ~= "Unknown"
			then
				chosen = b
				break
			end
		end
		env.publish(action, "PreferredBinding", chosen)
	end
	local function state(action: Instance): State
		local kind = tail(action.Type)
		assert(DEFAULTS[kind] ~= nil, "unsupported_input_action: " .. kind)
		local cur = states[action]
		if cur == nil or cur.kind ~= kind then
			cur = { kind = kind, value = DEFAULTS[kind] }
			states[action] = cur
		end
		return cur
	end
	local function update(action: Instance, cur: State, value: unknown)
		if cur.value == value then
			return
		end
		cur.value = value
		if cur.kind == "Bool" then
			env.fire(action, if value == true then "Pressed" else "Released")
		end
		env.fire(action, "StateChanged", value)
	end
	local function reset(action: Instance)
		local cur = state(action)
		update(action, cur, DEFAULTS[cur.kind])
	end
	local function fireAction(action: Instance, value: unknown, msg: string)
		local cur = state(action)
		assert(Datatypes.typeof(value) == TYPES[cur.kind], msg)
		if action.Enabled == false or action:FindFirstAncestorWhichIsA "DataModel" == nil then
			return
		end
		local ctx = action:FindFirstAncestorWhichIsA "InputContext"
		if ctx == nil or ctx.Enabled ~= false then
			update(action, cur, value)
		end
	end
	env.fake("InputAction.GetState", function(action: Instance): unknown
		return state(action).value
	end)
	env.fake("InputAction.Fire", function(action: Instance, value: unknown)
		fireAction(action, value, "InputAction:Fire state must match Type")
	end)
	env.fake("InputBinding.Fire", function(binding: Instance, value: unknown)
		assert(tail(env.propertyOf(binding, "Type")) == "Scriptable", "InputBinding:Fire requires a Scriptable binding")
		local action = binding.Parent
		if action and action:IsA "InputAction" then
			fireAction(action, value, "InputBinding:Fire state must match the action Type")
		end
	end)
	return {
		changed = function(object: Instance, property: string, hasChildren: boolean)
			if not WATCHED[property] then
				return
			end
			if object:IsA "InputBinding" then
				local prev, parent = owners[object], object.Parent
				owners[object] = if parent and parent:IsA "InputAction" then parent else nil
				if prev and env.isAlive(prev) then
					preferred(prev)
				end
				if parent and parent:IsA "InputAction" and parent ~= prev then
					preferred(parent)
				end
			elseif object:IsA "InputAction" and property == "Parent" then
				preferred(object)
			elseif property == "PreferredInput" and object:IsA "UserInputService" then
				for action in actions do
					preferred(action)
				end
			elseif property == "Parent" and hasChildren and next(actions) ~= nil then
				eachMatch(object, actions, preferred)
			end
			if property == "Type" and object:IsA "InputAction" then
				local cur = state(object)
				cur.value = DEFAULTS[cur.kind]
				env.fire(object, "StateChanged", cur.value)
			elseif property == "Enabled" and object.Enabled == false then
				if object:IsA "InputAction" then
					reset(object)
				elseif object:IsA "InputContext" then
					for action in states do
						if action:FindFirstAncestorWhichIsA "InputContext" == object then
							reset(action)
						end
					end
				end
			elseif property == "Parent" then
				if states[object] ~= nil then
					reset(object)
				end
				if hasChildren and next(states) ~= nil then
					eachMatch(object, states, reset)
				end
			end
		end,
		destroying = function(object: Instance)
			if object:IsA "InputAction" then
				destroying[object] = true
			elseif next(actions) ~= nil and #env.childrenOf(object) > 0 then
				eachMatch(object, actions, function(d)
					destroying[d] = true
				end)
			end
		end,
		released = function(action: Instance)
			states[action], actions[action], owners[action], destroying[action] = nil, nil, nil, nil
		end,
	}
end

return { attach = attach }
