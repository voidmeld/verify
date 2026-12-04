--!strict

local Input = require "./input"
local Wait = require "../core/wait"

export type Device = {
	key: (string, boolean) -> (),
	touch: (number, number, boolean) -> (),
	gamepad: (string, boolean) -> (),
}
export type Clock = Wait.Ops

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

return { keyboard = keyboard, gamepad = gamepad, tap = tap, walk = walk, act = act, waitForControl = Wait.awaitValue }
