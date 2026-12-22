--!strict

local Input = require "./input"
local Wait = require "../core/wait"

export type Button = "left" | "right" | "middle"
export type Phase = "begin" | "move" | "end"
export type Device = {
	key: (string, boolean) -> (),
	touch: (number, number, boolean) -> (),
	gamepad: (string, boolean) -> (),
	read mouse: ((Button, number, number, boolean) -> ())?,
	read move: ((number, number) -> ())?,
	read wheel: ((number, number, number) -> ())?,
	read stick: ((string, number, number) -> ())?,
	read trigger: ((string, number) -> ())?,
	read finger: ((number, number, number, Phase) -> ())?,
}
export type Clock = Wait.Ops
export type Point = { x: number, y: number }

local DRAG_STEPS = 8

local function need<T>(member: T?, name: string): T
	if member == nil then
		error(("the input device has no %s"):format(name), 0)
	end
	return member
end

local function glide(from: Point, to: Point, clock: Clock, seconds: number, steps: number?, visit: (Point) -> ())
	assert(seconds >= 0 and seconds < math.huge, "input duration must be finite and nonnegative")
	local count = steps or DRAG_STEPS
	assert(count >= 1 and count % 1 == 0, "a movement needs a positive whole number of steps")
	for index = 1, count do
		clock.sleep(seconds / count)
		local part = index / count
		visit { x = from.x + (to.x - from.x) * part, y = from.y + (to.y - from.y) * part }
	end
end

local function held(press: () -> (), body: () -> (), release: () -> ())
	Input.press(function(down)
		if down then
			press()
			body()
		else
			release()
		end
	end, function() end, 0)
end

local function click(device: Device, button: Button, at: Point, clock: Clock, seconds: number)
	local mouse = need(device.mouse, "mouse")
	Input.press(function(down)
		mouse(button, at.x, at.y, down)
	end, clock.sleep, seconds)
end

local function drag(
	device: Device,
	button: Button,
	from: Point,
	to: Point,
	clock: Clock,
	seconds: number,
	steps: number?
)
	local mouse, move = need(device.mouse, "mouse"), need(device.move, "move")
	local at = from
	move(from.x, from.y)
	held(function()
		mouse(button, from.x, from.y, true)
	end, function()
		glide(from, to, clock, seconds, steps, function(point)
			at = point
			move(point.x, point.y)
		end)
	end, function()
		mouse(button, at.x, at.y, false)
	end)
end

local function scroll(device: Device, at: Point, notches: number, clock: Clock, interval: number)
	local wheel = need(device.wheel, "wheel")
	assert(notches ~= 0 and notches % 1 == 0, "scroll needs a nonzero whole number of notches")
	assert(interval >= 0 and interval < math.huge, "input duration must be finite and nonnegative")
	for index = 1, math.abs(notches) do
		if index > 1 then
			clock.sleep(interval)
		end
		wheel(at.x, at.y, math.sign(notches))
	end
end

local function stick(device: Device, name: string, tilt: Point, clock: Clock, seconds: number)
	local set = need(device.stick, "stick")
	Input.press(function(down)
		set(name, if down then tilt.x else 0, if down then tilt.y else 0)
	end, clock.sleep, seconds)
end

local function trigger(device: Device, name: string, value: number, clock: Clock, seconds: number)
	local set = need(device.trigger, "trigger")
	Input.press(function(down)
		set(name, if down then value else 0)
	end, clock.sleep, seconds)
end

local function swipe(device: Device, from: Point, to: Point, clock: Clock, seconds: number, steps: number?)
	local finger = need(device.finger, "finger")
	local at = from
	held(function()
		finger(1, from.x, from.y, "begin")
	end, function()
		glide(from, to, clock, seconds, steps, function(point)
			at = point
			finger(1, point.x, point.y, "move")
		end)
	end, function()
		finger(1, at.x, at.y, "end")
	end)
end

local function pinch(
	device: Device,
	center: Point,
	fromGap: number,
	toGap: number,
	clock: Clock,
	seconds: number,
	steps: number?
)
	local finger = need(device.finger, "finger")
	assert(fromGap > 0 and toGap > 0 and fromGap < math.huge and toGap < math.huge, "a pinch needs positive gaps")
	local gap = fromGap
	local function spot(id: number): (number, number)
		return center.x + (if id == 1 then -gap else gap) / 2, center.y
	end
	local function send(id: number, phase: Phase)
		local x, y = spot(id)
		finger(id, x, y, phase)
	end
	held(function()
		send(1, "begin")
	end, function()
		held(function()
			send(2, "begin")
		end, function()
			glide({ x = fromGap, y = 0 }, { x = toGap, y = 0 }, clock, seconds, steps, function(point)
				gap = point.x
				send(1, "move")
				send(2, "move")
			end)
		end, function()
			send(2, "end")
		end)
	end, function()
		send(1, "end")
	end)
end

local function keyboard(device: { read key: (string, boolean) -> () }, code: string, clock: Clock, seconds: number)
	Input.press(function(down)
		device.key(code, down)
	end, clock.sleep, seconds)
end

local function gamepad(device: { read gamepad: (string, boolean) -> () }, button: string, clock: Clock, seconds: number)
	Input.press(function(down)
		device.gamepad(button, down)
	end, clock.sleep, seconds)
end

local function tap(
	device: { read touch: (number, number, boolean) -> () },
	x: number,
	y: number,
	clock: Clock,
	seconds: number
)
	Input.press(function(down)
		device.touch(x, y, down)
	end, clock.sleep, seconds)
end

local function walk<P>(points: { P }, leg: (P) -> (number, string)): (boolean, number?, string?)
	for index, point in points do
		local _, reason = leg(point)
		if reason ~= "arrived" and reason ~= "destination_reached" then
			return false, index, reason
		end
	end
	return true, nil, nil
end

local function act<T>(target: T, face: (T) -> boolean, interact: (T) -> ())
	if not face(target) then
		return false
	end
	interact(target)
	return true
end

return {
	keyboard = keyboard,
	gamepad = gamepad,
	tap = tap,
	click = click,
	drag = drag,
	scroll = scroll,
	stick = stick,
	trigger = trigger,
	swipe = swipe,
	pinch = pinch,
	walk = walk,
	act = act,
	waitForControl = Wait.awaitValue,
}
