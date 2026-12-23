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

local function need<T>(member: T?, name: string): T
	return member or error(("the input device has no %s"):format(name), 0)
end

local function glide(
	fx: number,
	fy: number,
	tx: number,
	ty: number,
	clock: Clock,
	sec: number,
	steps: number?,
	visit: (number, number) -> ()
)
	assert(sec >= 0 and sec < math.huge, "input duration must be finite and nonnegative")
	local n = steps or 8
	assert(n >= 1 and n % 1 == 0, "a movement needs a positive whole number of steps")
	local dt, dx, dy = sec / n, tx - fx, ty - fy
	for i = 1, n do
		clock.sleep(dt)
		visit(fx + dx * i / n, fy + dy * i / n)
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

local function stroke(
	from: Point,
	to: Point,
	clock: Clock,
	sec: number,
	steps: number?,
	start: (number, number) -> (),
	move: (number, number) -> (),
	stop: (number, number) -> ()
)
	local ax, ay = from.x, from.y
	held(function()
		start(ax, ay)
	end, function()
		glide(from.x, from.y, to.x, to.y, clock, sec, steps, function(x, y)
			ax, ay = x, y
			move(x, y)
		end)
	end, function()
		stop(ax, ay)
	end)
end

local function click(
	device: { read mouse: ((Button, number, number, boolean) -> ())? },
	button: Button,
	at: Point,
	clock: Clock,
	sec: number
)
	local m = need(device.mouse, "mouse")
	Input.press(function(down)
		m(button, at.x, at.y, down)
	end, clock.sleep, sec)
end

local function drag(device: Device, button: Button, from: Point, to: Point, clock: Clock, sec: number, steps: number?)
	local m, mv = need(device.mouse, "mouse"), need(device.move, "move")
	mv(from.x, from.y)
	stroke(
		from,
		to,
		clock,
		sec,
		steps,
		function(x, y)
			m(button, x, y, true)
		end,
		mv,
		function(x, y)
			m(button, x, y, false)
		end
	)
end

local function scroll(device: Device, at: Point, notches: number, clock: Clock, interval: number)
	local wheel = need(device.wheel, "wheel")
	assert(notches ~= 0 and notches % 1 == 0, "scroll needs a nonzero whole number of notches")
	assert(interval >= 0 and interval < math.huge, "input duration must be finite and nonnegative")
	local dir = math.sign(notches)
	for i = 1, math.abs(notches) do
		if i > 1 then
			clock.sleep(interval)
		end
		wheel(at.x, at.y, dir)
	end
end

local function stick(device: Device, name: string, tilt: Point, clock: Clock, sec: number)
	local set = need(device.stick, "stick")
	Input.press(function(down)
		set(name, if down then tilt.x else 0, if down then tilt.y else 0)
	end, clock.sleep, sec)
end

local function trigger(device: Device, name: string, value: number, clock: Clock, sec: number)
	local set = need(device.trigger, "trigger")
	Input.press(function(down)
		set(name, if down then value else 0)
	end, clock.sleep, sec)
end

local function swipe(
	device: { read finger: ((number, number, number, Phase) -> ())? },
	from: Point,
	to: Point,
	clock: Clock,
	sec: number,
	steps: number?
)
	local f = need(device.finger, "finger")
	stroke(from, to, clock, sec, steps, function(x, y)
		f(1, x, y, "begin")
	end, function(x, y)
		f(1, x, y, "move")
	end, function(x, y)
		f(1, x, y, "end")
	end)
end

local function pinch(
	device: Device,
	center: Point,
	fromGap: number,
	toGap: number,
	clock: Clock,
	sec: number,
	steps: number?
)
	local finger = need(device.finger, "finger")
	assert(fromGap > 0 and toGap > 0 and fromGap < math.huge and toGap < math.huge, "a pinch needs positive gaps")
	local gap = fromGap
	local function send(id: number, phase: Phase)
		finger(id, center.x + (if id == 1 then -gap else gap) / 2, center.y, phase)
	end
	held(function()
		send(1, "begin")
	end, function()
		held(function()
			send(2, "begin")
		end, function()
			glide(fromGap, 0, toGap, 0, clock, sec, steps, function(x)
				gap = x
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

local function keyboard(device: { read key: (string, boolean) -> () }, code: string, clock: Clock, sec: number)
	Input.press(function(down)
		device.key(code, down)
	end, clock.sleep, sec)
end

local function gamepad(device: { read gamepad: (string, boolean) -> () }, button: string, clock: Clock, sec: number)
	Input.press(function(down)
		device.gamepad(button, down)
	end, clock.sleep, sec)
end

local function tap(
	device: { read touch: (number, number, boolean) -> () },
	x: number,
	y: number,
	clock: Clock,
	sec: number
)
	Input.press(function(down)
		device.touch(x, y, down)
	end, clock.sleep, sec)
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

local function act<T>(target: T, face: (T) -> boolean, interact: (T) -> ()): boolean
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
