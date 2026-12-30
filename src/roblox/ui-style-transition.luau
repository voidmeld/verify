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

local function inward(t: number, style: string): number
	return if style == "Linear"
		then t
		elseif style == "Sine" then 1 - math.cos(t * math.pi / 2)
		elseif style == "Quad" then t * t
		elseif style == "Cubic" then t ^ 3
		elseif style == "Quart" then t ^ 4
		elseif style == "Quint" then t ^ 5
		elseif style == "Exponential" then 2 ^ (10 * (t - 1))
		elseif style == "Circular" then 1 - math.sqrt(1 - t * t)
		elseif style == "Back" then t * t * (2.70158 * t - 1.70158)
		elseif style == "Bounce" then 1 - bounce(1 - t)
		elseif style == "Elastic" then -(2 ^ (10 * (t - 1))) * math.sin((t - 1.075) * 2 * math.pi / 0.3)
		else error("unsupported_ui_style: unknown transition easing style " .. style, 0)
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
	local duration, delay = Values.number(f[1]), Values.number(f[6])
	assert(
		duration >= 0 and duration < math.huge,
		"unsupported_ui_style: transition duration must be finite and nonnegative"
	)
	assert(delay >= 0 and delay < math.huge, "unsupported_ui_style: transition delay must be finite and nonnegative")
	return {
		time = duration,
		delay = delay,
		style = Values.enumName(f[2], "EasingStyle"),
		direction = Values.enumName(f[3], "EasingDirection"),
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
	local function c(key: string | number): number
		return lerp(Values.number(left[key]), Values.number(right[key]), t)
	end
	if kind == "Rect" then
		local mn, mx =
			Values.vector(interpolate(left.Min, right.Min, t)), Values.vector(interpolate(left.Max, right.Max, t))
		return Datatypes.Rect.new(mn.X, mn.Y, mx.X, mx.Y)
	end
	return if kind == "Color3"
		then Datatypes.Color3.new(c "R", c "G", c "B")
		elseif kind == "Vector2" then Datatypes.Vector2.new(c "X", c "Y")
		elseif kind == "Vector2int16" then Datatypes.Vector2int16.new(c "X", c "Y")
		elseif kind == "Vector3" then Datatypes.Vector3.new(c "X", c "Y", c "Z")
		elseif kind == "UDim" then Datatypes.UDim.new(c "Scale", math.round(c "Offset"))
		elseif kind == "UDim2" then Datatypes.UDim2.new(c(1), math.round(c(2)), c(3), math.round(c(4)))
		else b
end

local INTERPOLATED =
	string.split("number boolean EnumItem CFrame Color3 Vector2 Vector2int16 Vector3 UDim UDim2 Rect", " ")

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
	motion.timing = if Names.kind(origin) == kind and table.find(INTERPOLATED, kind) then p else nil
end

local function running(motion: Motion, now: number): boolean
	local p = motion.timing
	return p ~= nil and now - motion.started - p.delay < p.time
end

local PAINTERS = { "UIGradient", "UICorner", "UIStroke" }

local function paintsOnly(property: string): boolean
	return property:match "Color3$" ~= nil or property:match "Transparency$" ~= nil
end

local function affectsGeometry(property: string, className: string): boolean
	return not paintsOnly(property) and not table.find(PAINTERS, className)
end

return {
	timing = timing,
	sample = sample,
	retarget = retarget,
	ease = ease,
	interpolate = interpolate,
	running = running,
	paintsOnly = paintsOnly,
	affectsGeometry = affectsGeometry,
}
