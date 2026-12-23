--!strict

local Datatypes = require "./datatypes"
local Names = require "./datatypes/names"
local Frames = require "./datatypes/cframe"
local Values = require "./ui-values"

export type Timing = { time: number, delay: number, style: string, direction: string }
export type Motion = { target: unknown, origin: unknown, started: number, timing: Timing? }

local function bounce(t: number): number
	if t < 1 / 2.75 then
		return 7.5625 * t * t
	elseif t < 2 / 2.75 then
		t -= 1.5 / 2.75
		return 7.5625 * t * t + 0.75
	elseif t < 2.5 / 2.75 then
		t -= 2.25 / 2.75
		return 7.5625 * t * t + 0.9375
	end
	t -= 2.625 / 2.75
	return 7.5625 * t * t + 0.984375
end

local INWARD: { [string]: (number) -> number } = {
	Linear = function(t)
		return t
	end,
	Sine = function(t)
		return 1 - math.cos(t * math.pi / 2)
	end,
	Quad = function(t)
		return t * t
	end,
	Cubic = function(t)
		return t ^ 3
	end,
	Quart = function(t)
		return t ^ 4
	end,
	Quint = function(t)
		return t ^ 5
	end,
	Exponential = function(t)
		return 2 ^ (10 * (t - 1))
	end,
	Circular = function(t)
		return 1 - math.sqrt(1 - t * t)
	end,
	Back = function(t)
		return t * t * (2.70158 * t - 1.70158)
	end,
	Bounce = function(t)
		return 1 - bounce(1 - t)
	end,
	Elastic = function(t)
		return -(2 ^ (10 * (t - 1))) * math.sin((t - 1.075) * 2 * math.pi / 0.3)
	end,
}

local function inward(t: number, style: string): number
	local fn = INWARD[style]
	if fn == nil then
		error("unsupported_ui_style: unknown transition easing style " .. style, 0)
	end
	return fn(t)
end

local function ease(t: number, style: string, direction: string): number
	if t <= 0 then
		return 0
	elseif t >= 1 then
		return 1
	elseif direction == "In" then
		return inward(t, style)
	elseif direction == "Out" then
		return 1 - inward(1 - t, style)
	end
	assert(direction == "InOut", "unsupported_ui_style: unknown transition easing direction " .. direction)
	if style == "Back" then
		local s, x = 1.70158 * 1.525, if t < 0.5 then 2 * t else 2 * t - 2
		return if t < 0.5 then x * x * ((s + 1) * x - s) / 2 else (x * x * ((s + 1) * x + s) + 2) / 2
	elseif style == "Elastic" then
		local x = 2 * t - 1
		return if t < 0.5
			then -0.5 * 2 ^ (10 * x) * math.sin((x - 0.1125) * 2 * math.pi / 0.45)
			else 1 + 0.5 * 2 ^ (-10 * x) * math.sin((x - 0.1125) * 2 * math.pi / 0.45)
	end
	return if t < 0.5 then inward(2 * t, style) / 2 else 1 - inward(2 - 2 * t, style) / 2
end

local function timing(value: unknown): Timing?
	if value == nil then
		return nil
	end
	assert(Names.kind(value) == "TweenInfo", "unsupported_ui_style: transition requires TweenInfo or a TweenInfo token")
	local f = Names.fields(value)
	local duration, delay = Values.number(f.Time), Values.number(f.DelayTime)
	assert(
		duration >= 0 and duration < math.huge,
		"unsupported_ui_style: transition duration must be finite and nonnegative"
	)
	assert(delay >= 0 and delay < math.huge, "unsupported_ui_style: transition delay must be finite and nonnegative")
	return {
		time = duration,
		delay = delay,
		style = Values.enumName(f.EasingStyle, "EasingStyle"),
		direction = Values.enumName(f.EasingDirection, "EasingDirection"),
	}
end

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

local function interpolate(a: unknown, b: unknown, t: number): unknown
	local kind = Names.kind(a)
	if kind ~= Names.kind(b) then
		return b
	elseif type(a) == "number" and type(b) == "number" then
		return lerp(a, b, t)
	elseif kind == "boolean" or kind == "EnumItem" then
		return if t < 0.5 then a else b
	elseif kind == "CFrame" then
		return Frames.expect(a, 1):Lerp(Frames.expect(b, 2), t)
	end
	local left, right = Names.fields(a), Names.fields(b)
	local function c(key: string): number
		return lerp(Values.number(left[key]), Values.number(right[key]), t)
	end
	local function at(slot: number): number
		return lerp(Values.number(left[slot]), Values.number(right[slot]), t)
	end
	if kind == "Color3" then
		return Datatypes.Color3.new(at(1), at(2), at(3))
	elseif kind == "Vector2" then
		return Datatypes.Vector2.new(at(1), at(2))
	elseif kind == "Vector2int16" then
		return Datatypes.Vector2int16.new(c "X", c "Y")
	elseif kind == "Vector3" then
		return Datatypes.Vector3.new(at(1), at(2), at(3))
	elseif kind == "UDim" then
		return Datatypes.UDim.new(at(1), math.round(at(2)))
	elseif kind == "UDim2" then
		return Datatypes.UDim2.new(at(1), math.round(at(2)), at(3), math.round(at(4)))
	elseif kind == "Rect" then
		local mn, mx =
			Values.vector(interpolate(left.Min, right.Min, t)), Values.vector(interpolate(left.Max, right.Max, t))
		return Datatypes.Rect.new(mn.X, mn.Y, mx.X, mx.Y)
	end
	return b
end

local INTERPOLATED = {
	number = true,
	boolean = true,
	EnumItem = true,
	CFrame = true,
	Color3 = true,
	Vector2 = true,
	Vector2int16 = true,
	Vector3 = true,
	UDim = true,
	UDim2 = true,
	Rect = true,
}

local function sample(motion: Motion, now: number): unknown
	local p = motion.timing
	if p == nil then
		return motion.target
	end
	local elapsed = now - motion.started - p.delay
	if elapsed < 0 then
		return motion.origin
	elseif elapsed >= p.time then
		return motion.target
	end
	return interpolate(motion.origin, motion.target, ease(elapsed / p.time, p.style, p.direction))
end

local function retarget(motion: Motion, target: unknown, p: Timing?, now: number)
	if target == motion.target then
		if p == nil or p.time == 0 and p.delay == 0 then
			motion.timing = nil
		end
		return
	end
	local origin, kind = sample(motion, now), Names.kind(target)
	motion.origin, motion.target, motion.started = origin, target, now
	motion.timing = if Names.kind(origin) == kind and INTERPOLATED[kind] then p else nil
end

local function running(motion: Motion, now: number): boolean
	local p = motion.timing
	return p ~= nil and now - motion.started - p.delay < p.time
end

return {
	timing = timing,
	sample = sample,
	retarget = retarget,
	ease = ease,
	interpolate = interpolate,
	running = running,
}
