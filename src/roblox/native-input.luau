--!strict

local Controls = require "./input-controls"
local engineGlobals = require "./engine-globals/read"
local Values = require "./input-values"

local Parse = Values.parse
export type Options = { controller: boolean? }
export type Driver = Values.Driver
export type Device = Values.Device
type Vector = { X: number, Y: number }
type VirtualInput = {
	SendKey: (VirtualInput, boolean, unknown, boolean) -> (),
	SendMouseButton: (VirtualInput, Vector, unknown, boolean, number) -> (),
	SendMousePosition: (VirtualInput, Vector) -> (),
	SendPointerAction: (VirtualInput, Vector, { Wheel: number }) -> (),
	SendTextInput: (VirtualInput, string) -> (),
	SendTouch: (VirtualInput, number, unknown, Vector) -> (),
}
type InputService =
	{ CreateVirtualInput: (InputService) -> VirtualInput?, TouchEnabled: boolean, MouseEnabled: boolean }
type RunService = { IsRunning: (RunService) -> boolean, IsClient: (RunService) -> boolean }
type Globals = {
	game: { GetService: ((unknown, "UserInputService") -> InputService) & ((unknown, "RunService") -> RunService) }?,
	Enum: { KeyCode: { [string]: unknown }, UserInputType: { [string]: unknown }, UserInputState: { [string]: unknown } },
	Vector2: { new: (number, number) -> Vector },
}
export type GuiTarget = { AbsolutePosition: Vector, AbsoluteSize: Vector }

local TOUCH_STATES = { begin = "Begin", move = "Change", ["end"] = "End" }
local BUTTON_NAMES = { left = "MouseButton1", right = "MouseButton2", middle = "MouseButton3" }

local function screenCenter(target: GuiTarget): { x: number, y: number }
	local globals: { game: { GetService: (unknown, string) -> { GetGuiInset: (unknown) -> (Vector, Vector) } }? } =
		engineGlobals()
	local inset = assert(globals.game, "a GUI target requires a Roblox engine"):GetService("GuiService"):GetGuiInset()
	assert(target.AbsoluteSize.X > 0 and target.AbsoluteSize.Y > 0, "GUI target has no rendered area")
	return {
		x = target.AbsolutePosition.X + target.AbsoluteSize.X / 2 + inset.X,
		y = target.AbsolutePosition.Y + target.AbsoluteSize.Y / 2 + inset.Y,
	}
end

local function reject(bad: boolean, reason: string)
	if bad then
		error("unsupported_native_input: " .. reason, 0)
	end
end

local function native(options: Options?): Values.Driver?
	local globals: Globals = engineGlobals()
	local game = assert(globals.game, "virtual input requires a Roblox engine")
	local run = game:GetService "RunService"
	assert(run:IsRunning() and run:IsClient(), "virtual input requires a live client")
	local service = game:GetService "UserInputService"
	local device = service:CreateVirtualInput()
	if device == nil then
		return nil
	end
	local controller = options ~= nil and options.controller == true
	local touchable = pcall(function(): unknown
		return device.SendTouch
	end)
	local keys: { [string]: boolean }, buttons: { [string]: Values.Pointer }, touches: { [number]: Values.Touch }, closed =
		{}, {}, {}, false
	local function guard<T>(fn: (T) -> ()): (T) -> ()
		return function(v: T)
			assert(not closed, "input is closed")
			fn(v)
		end
	end
	local function sendKey(v: Values.Key)
		device:SendKey(v.down, assert(globals.Enum.KeyCode[v.code], "unknown key code: " .. v.code), false)
		keys[v.code] = if v.down then true else nil
	end
	local function sendPointer(v: Values.Pointer)
		local pos = globals.Vector2.new(v.x, v.y)
		device:SendMousePosition(pos)
		device:SendMouseButton(pos, globals.Enum.UserInputType[BUTTON_NAMES[v.button]], v.down, 0)
		buttons[v.button] = if v.down then v else nil
	end
	local function sendTouch(v: Values.Touch)
		assert((touches[v.id] ~= nil) == (v.phase ~= "begin"), "touch " .. tostring(v.id) .. " is in the wrong phase")
		local pos = globals.Vector2.new(v.x, v.y)
		if touchable then
			device:SendTouch(v.id, globals.Enum.UserInputState[TOUCH_STATES[v.phase]], pos)
		else
			reject(not service.TouchEnabled or service.MouseEnabled, "a touch outside touch mode")
			reject(
				v.phase == "begin" and next(touches) ~= nil,
				"this engine's VirtualInput has no SendTouch, so it holds one touch at a time"
			)
			device:SendMousePosition(pos)
			if v.phase ~= "move" then
				device:SendMouseButton(pos, globals.Enum.UserInputType.MouseButton1, v.phase == "begin", 0)
			end
		end
		touches[v.id] = if v.phase == "end" then nil else v
	end
	local function requireController(control: string)
		reject(
			not controller,
			control
				.. " needs the Studio Controller Emulator; VirtualInput has no controller call, so pass controller = true when the emulator is on"
		)
	end
	local function setKey(code: string, down: boolean)
		if (keys[code] == true) ~= down then
			sendKey { code = code, down = down }
		end
	end
	local function sendButton(name: string, down: boolean)
		requireController(name)
		local code = Controls.BUTTON_KEYS[name]
		if code == nil then
			error("unsupported_native_input: the Studio Controller Emulator maps no key to " .. name, 0)
		end
		setKey(code, down)
	end
	return {
		key = guard(sendKey),
		pointer = guard(sendPointer),
		text = guard(function(v: string)
			device:SendTextInput(v)
		end),
		move = guard(function(v: Values.Point)
			local at = Parse.move(v)
			device:SendMousePosition(globals.Vector2.new(at.x, at.y))
		end),
		wheel = guard(function(v: Values.Wheel)
			local t = Parse.wheel(v)
			device:SendPointerAction(globals.Vector2.new(t.x, t.y), { Wheel = t.delta })
		end),
		touch = guard(function(v: Values.Touch)
			sendTouch(Parse.touch(v))
		end),
		gamepad = guard(function(v: Values.Control)
			local c = Parse.gamepad(v)
			sendButton(c.button, c.down)
		end),
		stick = guard(function(v: Values.Stick)
			local t = Parse.stick(v)
			requireController(t.stick)
			reject(
				t.x % 1 ~= 0 or t.y % 1 ~= 0,
				"the Studio Controller Emulator holds only -1, 0 or 1 on each stick axis"
			)
			local m = Controls.STICK_KEYS[t.stick]
			setKey(m.right, t.x > 0)
			setKey(m.left, t.x < 0)
			setKey(m.up, t.y > 0)
			setKey(m.down, t.y < 0)
		end),
		trigger = guard(function(v: Values.Trigger)
			local p = Parse.trigger(v)
			requireController(p.trigger)
			reject(p.value % 1 ~= 0, "the Studio Controller Emulator holds only 0 or 1 on a trigger")
			sendButton(p.trigger, p.value == 1)
		end),
		close = function()
			if closed then
				return
			end
			closed = true
			local failures: { string } = {}
			local function try<T>(fn: (T) -> (), arg: T)
				local ok, err = pcall(function(): unknown
					fn(arg)
					return nil
				end)
				if not ok then
					table.insert(failures, tostring(err))
				end
			end
			for code in table.clone(keys) do
				try(sendKey, { code = code, down = false })
			end
			for _, v in table.clone(buttons) do
				try(sendPointer, { x = v.x, y = v.y, button = v.button, down = false })
			end
			for _, v in table.clone(touches) do
				local ended: Values.Touch = { id = v.id, x = v.x, y = v.y, phase = "end" }
				try(sendTouch, ended)
			end
			assert(#failures == 0, table.concat(failures, "; "))
		end,
	}
end

return { native = native, device = Values.device, screenCenter = screenCenter }
