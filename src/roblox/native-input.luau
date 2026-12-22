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
type InputService = {
	CreateVirtualInput: (InputService) -> VirtualInput?,
	TouchEnabled: boolean,
	MouseEnabled: boolean,
}
type RunService = { IsRunning: (RunService) -> boolean, IsClient: (RunService) -> boolean }
type Globals = {
	game: {
		GetService: ((unknown, "UserInputService") -> InputService) & ((unknown, "RunService") -> RunService),
	}?,
	Enum: {
		KeyCode: { [string]: unknown },
		UserInputType: { [string]: unknown },
		UserInputState: { [string]: unknown },
	},
	Vector2: { new: (number, number) -> Vector },
}
export type GuiTarget = { AbsolutePosition: Vector, AbsoluteSize: Vector }
local function screenCenter(target: GuiTarget): { x: number, y: number }
	local globals: { game: { GetService: (unknown, string) -> { GetGuiInset: (unknown) -> (Vector, Vector) } }? } =
		engineGlobals()
	local game = assert(globals.game, "a GUI target requires a Roblox engine")
	local inset = game:GetService("GuiService"):GetGuiInset()
	assert(target.AbsoluteSize.X > 0 and target.AbsoluteSize.Y > 0, "GUI target has no rendered area")
	return {
		x = target.AbsolutePosition.X + target.AbsoluteSize.X / 2 + inset.X,
		y = target.AbsolutePosition.Y + target.AbsoluteSize.Y / 2 + inset.Y,
	}
end

local TOUCH_STATES = { begin = "Begin", move = "Change", ["end"] = "End" }

local function native(options: Options?): Values.Driver?
	local globals: Globals = engineGlobals()
	local game = globals.game
	assert(game ~= nil, "virtual input requires a Roblox engine")
	local run = game:GetService "RunService"
	assert(run:IsRunning() and run:IsClient(), "virtual input requires a live client")
	local service = game:GetService "UserInputService"
	local input = service:CreateVirtualInput()
	if input == nil then
		return nil
	end
	local device = input
	local controller = options ~= nil and options.controller == true
	local touchable = pcall(function(): unknown
		return device.SendTouch
	end)
	local keys: { [string]: boolean } = {}
	local buttons: { [string]: Values.Pointer } = {}
	local touches: { [number]: Values.Touch } = {}
	local closed = false
	local names = { left = "MouseButton1", right = "MouseButton2", middle = "MouseButton3" }
	local function ensureOpen()
		assert(not closed, "input is closed")
	end
	local function unsupported(reason: string): never
		error("unsupported_native_input: " .. reason, 0)
	end
	local function sendKey(value: Values.Key)
		local code = globals.Enum.KeyCode[value.code]
		assert(code ~= nil, "unknown key code: " .. value.code)
		device:SendKey(value.down, code, false)
		if value.down then
			keys[value.code] = true
		else
			keys[value.code] = nil
		end
	end
	local function sendPointer(value: Values.Pointer)
		local position = globals.Vector2.new(value.x, value.y)
		device:SendMousePosition(position)
		device:SendMouseButton(position, globals.Enum.UserInputType[names[value.button]], value.down, 0)
		if value.down then
			buttons[value.button] = value
		else
			buttons[value.button] = nil
		end
	end
	local function sendTouch(value: Values.Touch)
		local known = touches[value.id] ~= nil
		assert(known == (value.phase ~= "begin"), "touch " .. tostring(value.id) .. " is in the wrong phase")
		local position = globals.Vector2.new(value.x, value.y)
		if touchable then
			device:SendTouch(value.id, globals.Enum.UserInputState[TOUCH_STATES[value.phase]], position)
		else
			if not service.TouchEnabled or service.MouseEnabled then
				unsupported "a touch outside touch mode"
			end
			if value.phase == "begin" and next(touches) ~= nil then
				unsupported "this engine's VirtualInput has no SendTouch, so it holds one touch at a time"
			end
			device:SendMousePosition(position)
			if value.phase ~= "move" then
				device:SendMouseButton(position, globals.Enum.UserInputType.MouseButton1, value.phase == "begin", 0)
			end
		end
		touches[value.id] = if value.phase == "end" then nil else value
	end
	local function requireController(control: string)
		if not controller then
			unsupported(
				control
					.. " needs the Studio Controller Emulator; VirtualInput has no controller call, so pass controller = true when the emulator is on"
			)
		end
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
			unsupported("the Studio Controller Emulator maps no key to " .. name)
		end
		setKey(code, down)
	end
	local function sendStick(name: string, x: number, y: number)
		requireController(name)
		if x % 1 ~= 0 or y % 1 ~= 0 then
			unsupported "the Studio Controller Emulator holds only -1, 0 or 1 on each stick axis"
		end
		local map = Controls.STICK_KEYS[name]
		setKey(map.right, x > 0)
		setKey(map.left, x < 0)
		setKey(map.up, y > 0)
		setKey(map.down, y < 0)
	end
	return {
		key = function(value)
			ensureOpen()
			sendKey(value)
		end,
		pointer = function(value)
			ensureOpen()
			sendPointer(value)
		end,
		text = function(value)
			ensureOpen()
			device:SendTextInput(value)
		end,
		move = function(value)
			ensureOpen()
			local at = Parse.move(value)
			device:SendMousePosition(globals.Vector2.new(at.x, at.y))
		end,
		wheel = function(value)
			ensureOpen()
			local turn = Parse.wheel(value)
			device:SendPointerAction(globals.Vector2.new(turn.x, turn.y), { Wheel = turn.delta })
		end,
		touch = function(value)
			ensureOpen()
			sendTouch(Parse.touch(value))
		end,
		gamepad = function(value)
			ensureOpen()
			local control = Parse.gamepad(value)
			sendButton(control.button, control.down)
		end,
		stick = function(value)
			ensureOpen()
			local tilt = Parse.stick(value)
			sendStick(tilt.stick, tilt.x, tilt.y)
		end,
		trigger = function(value)
			ensureOpen()
			local pull = Parse.trigger(value)
			requireController(pull.trigger)
			if pull.value % 1 ~= 0 then
				unsupported "the Studio Controller Emulator holds only 0 or 1 on a trigger"
			end
			sendButton(pull.trigger, pull.value == 1)
		end,
		close = function()
			if closed then
				return
			end
			closed = true
			local failures: { string } = {}
			local function attempt(release: () -> ())
				local ok, err = pcall(function(): unknown
					release()
					return nil
				end)
				if not ok then
					table.insert(failures, tostring(err))
				end
			end
			for code in table.clone(keys) do
				attempt(function()
					sendKey { code = code, down = false }
				end)
			end
			for _, value in table.clone(buttons) do
				attempt(function()
					sendPointer { x = value.x, y = value.y, button = value.button, down = false }
				end)
			end
			for _, value in table.clone(touches) do
				attempt(function()
					sendTouch { id = value.id, x = value.x, y = value.y, phase = "end" }
				end)
			end
			assert(#failures == 0, table.concat(failures, "; "))
		end,
	}
end

return { native = native, device = Values.device, screenCenter = screenCenter }
