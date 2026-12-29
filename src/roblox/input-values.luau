--!strict

local Controls = require "./input-controls"

export type Button = "left" | "right" | "middle"
export type Phase = "begin" | "move" | "end"
export type Key = { code: string, down: boolean }
export type Pointer = { x: number, y: number, button: Button, down: boolean }
export type Point = { x: number, y: number }
export type Wheel = { x: number, y: number, delta: number }
export type Touch = { id: number, x: number, y: number, phase: Phase }
export type Finger = { x: number, y: number, down: boolean }
export type Activations<T> = { [T]: { released: number, count: number } }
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

local MAX_TOUCH_ID, SINGLE_TOUCH = 2 ^ 31 - 1, 0
local CONTROL_SET: { [string]: boolean } = {}
for _, name in Controls.CONTROLS do
	CONTROL_SET[name] = true
end

local function fields(value: unknown): { [string]: unknown }
	assert(type(value) == "table", "expected input record")
	local result: { [string]: unknown } = {}
	for k, v in value do
		if type(k) == "string" then
			result[k] = v
		end
	end
	return result
end
local function toSet<T>(list: { T }): { [T]: boolean }
	local set: { [T]: boolean } = {}
	for _, item in list do
		set[item] = true
	end
	return set
end
local function countActivation<T>(activations: Activations<T>, target: T, now: number, window: number): number
	local previous = activations[target]
	local count = if previous and now - previous.released < window then previous.count + 1 else 0
	activations[target] = { released = now, count = count }
	return count
end
local function finite(value: unknown, label: string): number
	assert(type(value) == "number" and value == value and math.abs(value) < math.huge, "invalid " .. label)
	return value
end
local function flag(value: unknown, label: string): boolean
	assert(type(value) == "boolean", "invalid " .. label)
	return value
end
local parse = {}
function parse.key(value: unknown): Key
	local r = fields(value)
	assert(type(r.code) == "string" and r.code ~= "" and type(r.down) == "boolean", "invalid key")
	return { code = r.code, down = r.down }
end
function parse.pointer(value: unknown): Pointer
	local r = fields(value)
	local b = r.button
	assert(b == "left" or b == "right" or b == "middle", "invalid pointer button")
	return {
		x = finite(r.x, "pointer x"),
		y = finite(r.y, "pointer y"),
		button = if b == "left" then "left" elseif b == "right" then "right" else "middle",
		down = flag(r.down, "pointer state"),
	}
end
function parse.text(value: unknown): string
	assert(type(value) == "string", "expected text")
	return value
end
function parse.move(value: unknown): Point
	local r = fields(value)
	return { x = finite(r.x, "pointer x"), y = finite(r.y, "pointer y") }
end
function parse.wheel(value: unknown): Wheel
	local r = fields(value)
	local delta = finite(r.delta, "wheel delta")
	assert(delta ~= 0, "a wheel needs a nonzero delta")
	return { x = finite(r.x, "pointer x"), y = finite(r.y, "pointer y"), delta = delta }
end
function parse.touch(value: unknown): Touch
	local r = fields(value)
	local id, phase = finite(r.id, "touch id"), r.phase
	assert(id >= 0 and id % 1 == 0 and id <= MAX_TOUCH_ID, "a touch id must be a nonnegative integer")
	assert(phase == "begin" or phase == "move" or phase == "end", "a touch phase must be begin, move or end")
	return {
		id = id,
		x = finite(r.x, "touch x"),
		y = finite(r.y, "touch y"),
		phase = if phase == "begin" then "begin" elseif phase == "move" then "move" else "end",
	}
end
function parse.finger(value: unknown): Finger
	local r = fields(value)
	return { x = finite(r.x, "finger x"), y = finite(r.y, "finger y"), down = flag(r.down, "finger state") }
end
function parse.gamepad(value: unknown): Control
	local r = fields(value)
	local name = r.button
	assert(
		type(name) == "string" and CONTROL_SET[name] and not Controls.STICKS[name],
		"unknown controller button " .. tostring(name)
	)
	return { button = name, down = flag(r.down, "controller button state") }
end
function parse.stick(value: unknown): Stick
	local r = fields(value)
	local name = r.stick
	assert(type(name) == "string" and Controls.STICKS[name], "a stick must be Thumbstick1 or Thumbstick2")
	local x, y = finite(r.x, "stick x"), finite(r.y, "stick y")
	assert(math.abs(x) <= 1 and math.abs(y) <= 1, "stick values must be between -1 and 1")
	return { stick = name, x = x, y = y }
end
function parse.trigger(value: unknown): Trigger
	local r = fields(value)
	local name = r.trigger
	assert(type(name) == "string" and Controls.TRIGGERS[name], "a trigger must be ButtonL2 or ButtonR2")
	local amount = finite(r.value, "trigger value")
	assert(amount >= 0 and amount <= 1, "a trigger value must be between 0 and 1")
	return { trigger = name, value = amount }
end

local function device(driver: Driver): Device
	return {
		key = function(code, down)
			driver.key { code = code, down = down }
		end,
		touch = function(x, y, down)
			driver.touch { id = SINGLE_TOUCH, x = x, y = y, phase = if down then "begin" else "end" }
		end,
		gamepad = function(button, down)
			driver.gamepad { button = button, down = down }
		end,
		mouse = function(button, x, y, down)
			driver.pointer { x = x, y = y, button = button, down = down }
		end,
		move = function(x, y)
			driver.move { x = x, y = y }
		end,
		wheel = function(x, y, delta)
			driver.wheel { x = x, y = y, delta = delta }
		end,
		stick = function(name, x, y)
			driver.stick { stick = name, x = x, y = y }
		end,
		trigger = function(name, value)
			driver.trigger { trigger = name, value = value }
		end,
		finger = function(id, x, y, phase)
			driver.touch { id = id, x = x, y = y, phase = phase }
		end,
	}
end

return {
	device = device,
	fields = fields,
	toSet = toSet,
	countActivation = countActivation,
	parse = parse,
}
