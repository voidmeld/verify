--!strict

local Controls = require "./input-controls"

export type Button = "left" | "right" | "middle"
export type Phase = "begin" | "move" | "end"
export type Key = { code: string, down: boolean }
export type Pointer = { x: number, y: number, button: Button, down: boolean }
export type Point = { x: number, y: number }
export type Wheel = { x: number, y: number, delta: number }
export type Touch = { id: number, x: number, y: number, phase: Phase }
export type Control = { button: string, down: boolean }
export type Stick = { stick: string, x: number, y: number }
export type Trigger = { trigger: string, value: number }
export type Backend = {
	key: (Key) -> (),
	pointer: (Pointer) -> (),
	text: (string) -> (),
	close: () -> (),
	read move: ((Point) -> ())?,
	read wheel: ((Wheel) -> ())?,
	read touch: ((Touch) -> ())?,
	read gamepad: ((Control) -> ())?,
	read stick: ((Stick) -> ())?,
	read trigger: ((Trigger) -> ())?,
}
export type Driver = {
	key: (Key) -> (),
	pointer: (Pointer) -> (),
	text: (string) -> (),
	close: () -> (),
	move: (Point) -> (),
	wheel: (Wheel) -> (),
	touch: (Touch) -> (),
	gamepad: (Control) -> (),
	stick: (Stick) -> (),
	trigger: (Trigger) -> (),
}
export type Device = {
	key: (string, boolean) -> (),
	touch: (number, number, boolean) -> (),
	gamepad: (string, boolean) -> (),
	mouse: (Button, number, number, boolean) -> (),
	move: (number, number) -> (),
	wheel: (number, number, number) -> (),
	stick: (string, number, number) -> (),
	trigger: (string, number) -> (),
	finger: (number, number, number, Phase) -> (),
}

local MAX_TOUCH_ID = 2 ^ 31 - 1
local SINGLE_TOUCH = 0

local function fields(value: unknown): { [string]: unknown }
	assert(type(value) == "table", "expected input record")
	local result: { [string]: unknown } = {}
	for key, item in value do
		if type(key) == "string" then
			result[key] = item
		end
	end
	return result
end
local function finite(value: unknown, label: string): number
	assert(type(value) == "number" and value == value and math.abs(value) < math.huge, "invalid " .. label)
	return value
end
local function flag(value: unknown, label: string): boolean
	assert(type(value) == "boolean", "invalid " .. label)
	return value
end
local function key(value: unknown): Key
	local record = fields(value)
	assert(type(record.code) == "string" and record.code ~= "" and type(record.down) == "boolean", "invalid key")
	return { code = record.code, down = record.down }
end
local function buttonName(value: unknown): Button
	assert(value == "left" or value == "right" or value == "middle", "invalid pointer button")
	return if value == "left" then "left" elseif value == "right" then "right" else "middle"
end
local function pointer(value: unknown): Pointer
	local record = fields(value)
	return {
		x = finite(record.x, "pointer x"),
		y = finite(record.y, "pointer y"),
		button = buttonName(record.button),
		down = flag(record.down, "pointer state"),
	}
end
local function text(value: unknown): string
	assert(type(value) == "string", "expected text")
	return value
end
local function move(value: unknown): Point
	local record = fields(value)
	return { x = finite(record.x, "pointer x"), y = finite(record.y, "pointer y") }
end
local function wheel(value: unknown): Wheel
	local record = fields(value)
	local delta = finite(record.delta, "wheel delta")
	assert(delta ~= 0, "a wheel needs a nonzero delta")
	return { x = finite(record.x, "pointer x"), y = finite(record.y, "pointer y"), delta = delta }
end
local function touch(value: unknown): Touch
	local record = fields(value)
	local id = finite(record.id, "touch id")
	assert(id >= 0 and id % 1 == 0 and id <= MAX_TOUCH_ID, "a touch id must be a nonnegative integer")
	local phase = record.phase
	assert(phase == "begin" or phase == "move" or phase == "end", "a touch phase must be begin, move or end")
	return {
		id = id,
		x = finite(record.x, "touch x"),
		y = finite(record.y, "touch y"),
		phase = if phase == "begin" then "begin" elseif phase == "move" then "move" else "end",
	}
end
local function gamepad(value: unknown): Control
	local record = fields(value)
	local name = record.button
	assert(
		type(name) == "string" and table.find(Controls.CONTROLS, name) ~= nil and not Controls.STICKS[name],
		"unknown controller button " .. tostring(name)
	)
	return { button = name, down = flag(record.down, "controller button state") }
end
local function stick(value: unknown): Stick
	local record = fields(value)
	local name = record.stick
	assert(type(name) == "string" and Controls.STICKS[name], "a stick must be Thumbstick1 or Thumbstick2")
	local x, y = finite(record.x, "stick x"), finite(record.y, "stick y")
	assert(math.abs(x) <= 1 and math.abs(y) <= 1, "stick values must be between -1 and 1")
	return { stick = name, x = x, y = y }
end
local function trigger(value: unknown): Trigger
	local record = fields(value)
	local name = record.trigger
	assert(type(name) == "string" and Controls.TRIGGERS[name], "a trigger must be ButtonL2 or ButtonR2")
	local amount = finite(record.value, "trigger value")
	assert(amount >= 0 and amount <= 1, "a trigger value must be between 0 and 1")
	return { trigger = name, value = amount }
end

local function device(driver: Driver): Device
	return {
		key = function(code: string, down: boolean)
			driver.key { code = code, down = down }
		end,
		touch = function(x: number, y: number, down: boolean)
			driver.touch { id = SINGLE_TOUCH, x = x, y = y, phase = if down then "begin" else "end" }
		end,
		gamepad = function(button: string, down: boolean)
			driver.gamepad { button = button, down = down }
		end,
		mouse = function(button: Button, x: number, y: number, down: boolean)
			driver.pointer { x = x, y = y, button = button, down = down }
		end,
		move = function(x: number, y: number)
			driver.move { x = x, y = y }
		end,
		wheel = function(x: number, y: number, delta: number)
			driver.wheel { x = x, y = y, delta = delta }
		end,
		stick = function(stick: string, x: number, y: number)
			driver.stick { stick = stick, x = x, y = y }
		end,
		trigger = function(name: string, value: number)
			driver.trigger { trigger = name, value = value }
		end,
		finger = function(id: number, x: number, y: number, phase: Phase)
			driver.touch { id = id, x = x, y = y, phase = phase }
		end,
	}
end

return {
	device = device,
	fields = fields,
	parse = {
		key = key,
		pointer = pointer,
		text = text,
		move = move,
		wheel = wheel,
		touch = touch,
		gamepad = gamepad,
		stick = stick,
		trigger = trigger,
	},
}
