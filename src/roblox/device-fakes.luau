--!strict

local Environment = require "./environment-types"
local D = require "./datatypes"

export type Options = {
	preferredInput: D.EnumMember,
	touch: boolean,
	keyboard: boolean,
	mouse: boolean,
	gamepad: boolean,
	topLeft: D.Vector2Value,
	bottomRight: D.Vector2Value,
	topbar: D.RectValue,
}
type Engine = { environment: Environment.Environment, service: (string) -> Environment.Instance }

local EMPTY_QUERIES = { "GetKeysPressed", "GetMouseButtonsPressed" }
local FALSE_QUERIES = { "IsKeyDown", "IsMouseButtonPressed", "IsGamepadButtonDown" }
local function fin(n: number): boolean
	return n == n and math.abs(n) < math.huge
end
local function nonNeg(v: D.Vector2Value): boolean
	return v.X >= 0 and v.Y >= 0 and v.X < math.huge and v.Y < math.huge
end

local function configure(engine: Engine, o: Options)
	local env, input, gui = engine.environment, engine.service "UserInputService", engine.service "GuiService"
	local tl, br, tb, pref = o.topLeft, o.bottomRight, o.topbar, o.preferredInput
	assert(
		D.typeName(pref) == "EnumItem" and D.enumType(pref) == "PreferredInput",
		"device requires Enum.PreferredInput"
	)
	local caps = type(o.touch) == "boolean"
		and type(o.keyboard) == "boolean"
		and type(o.mouse) == "boolean"
		and type(o.gamepad) == "boolean"
	assert(caps, "device capabilities must be boolean")
	assert(D.typeName(tl) == "Vector2" and D.typeName(br) == "Vector2", "device inset requires Vector2")
	assert(nonNeg(tl) and nonNeg(br), "device insets must be finite and nonnegative")
	assert(D.typeName(tb) == "Rect", "device topbar requires Rect")
	assert(fin(tb.Min.X) and fin(tb.Min.Y) and fin(tb.Max.X) and fin(tb.Max.Y), "device topbar must be finite")
	local p = pref.Name
	assert(
		(p ~= "Touch" or o.touch)
			and (p ~= "Gamepad" or o.gamepad)
			and (p ~= "KeyboardAndMouse" or o.keyboard or o.mouse),
		"preferred input requires an enabled device"
	)
	env.fake("GuiService.GetGuiInset", function(): (D.Vector2Value, D.Vector2Value)
		return tl, br
	end)
	env.publish(gui, "TopbarInset", tb)
	env.publish(input, "TouchEnabled", o.touch)
	env.publish(input, "KeyboardEnabled", o.keyboard)
	env.publish(input, "MouseEnabled", o.mouse)
	env.publish(input, "GamepadEnabled", o.gamepad)
	env.publish(input, "PreferredInput", pref)
	for _, name in EMPTY_QUERIES do
		env.fake("UserInputService." .. name, function(): { unknown }
			return {}
		end)
	end
	for _, name in FALSE_QUERIES do
		env.fake("UserInputService." .. name, function(): boolean
			return false
		end)
	end
end

return { configure = configure }
