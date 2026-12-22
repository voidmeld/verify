--!strict

local GuiActivation = require "./gui-activation"
local Input = require "./input"
local Player = require "./player"
local Shape = require "../core/shape"
local Wait = require "../core/wait"

export type Point = { x: number, y: number }
export type Rect = { read x: number, read y: number, read width: number, read height: number }
export type Seen = {
	read rect: Rect,
	read shown: Rect?,
	read visible: boolean,
	read enabled: boolean,
	read scroll: Rect?,
}
export type Target = {
	read see: () -> Seen?,
	read reaches: (at: Point) -> boolean,
}
export type Toward = "up" | "down" | "left" | "right"
export type Pointer = {
	read press: (at: Point, seconds: number) -> (),
	read scroll: ((area: Rect, toward: Toward) -> ())?,
}
export type MouseDevice = {
	read mouse: ((button: "left" | "right" | "middle", x: number, y: number, down: boolean) -> ())?,
	read wheel: ((x: number, y: number, delta: number) -> ())?,
}
export type TouchDevice = {
	read touch: (x: number, y: number, down: boolean) -> (),
	read finger: ((id: number, x: number, y: number, phase: "begin" | "move" | "end") -> ())?,
}
export type Prompt = { read shown: boolean, read holdSeconds: number }
export type Timing = {
	read clock: Wait.Ops,
	read confirm: () -> boolean,
	read timeoutSeconds: number?,
	read confirmSeconds: number?,
	read stillSeconds: number?,
	read pollSeconds: number?,
	read attempts: number?,
}
export type PressOptions = {
	read target: Target,
	read pointer: Pointer,
	read timing: Timing,
	read holdSeconds: number?,
}
export type HoldOptions = {
	read prompt: () -> Prompt?,
	read press: (seconds: number) -> (),
	read timing: Timing,
	read marginSeconds: number?,
}
export type Reason =
	"confirmed"
	| "already_confirmed"
	| "unconfirmed"
	| "absent"
	| "hidden"
	| "disabled"
	| "moving"
	| "covered"
	| "outside"
export type Outcome = {
	ok: boolean,
	reason: Reason,
	point: Point?,
	presses: number,
	scrolls: number,
	seconds: number,
}

type Limits = { timeout: number, confirm: number, still: number, poll: number, attempts: number }
type Ready = { reason: Reason, press: (() -> ())? }

local MOVED_PIXELS = 0.5
local MAX_TURNS = 1
local FRACTIONS = table.freeze { 0.5, 0.25, 0.75, 0.1, 0.9 }
local SWIPE_SECONDS = 0.3
local SWIPE_STEPS = 8
local SWIPE_REACH = 0.3

local function limitsOf(timing: Timing): Limits
	local limits: Limits = {
		timeout = Shape.nonnegativeNumber(timing.timeoutSeconds or 10, "control timeoutSeconds"),
		confirm = Shape.nonnegativeNumber(timing.confirmSeconds or 3, "control confirmSeconds"),
		still = Shape.nonnegativeNumber(timing.stillSeconds or 0.1, "control stillSeconds"),
		poll = Shape.nonnegativeNumber(timing.pollSeconds or 0.05, "control pollSeconds"),
		attempts = timing.attempts or 1,
	}
	assert(limits.poll > 0, "control pollSeconds must be positive")
	assert(limits.attempts >= 1 and limits.attempts % 1 == 0, "control attempts must be a positive whole number")
	return limits
end

local function same(a: Rect, b: Rect): boolean
	return math.abs(a.x - b.x) <= MOVED_PIXELS
		and math.abs(a.y - b.y) <= MOVED_PIXELS
		and math.abs(a.width - b.width) <= MOVED_PIXELS
		and math.abs(a.height - b.height) <= MOVED_PIXELS
end

type Spot = { point: Point, away: number, order: number }

local function pick(shown: Rect?, reaches: (Point) -> boolean): Point?
	if shown == nil or not (shown.width > 0 and shown.height > 0) then
		return nil
	end
	local spots: { Spot } = {}
	for _, down in FRACTIONS do
		for _, across in FRACTIONS do
			table.insert(spots, {
				point = { x = shown.x + shown.width * across, y = shown.y + shown.height * down },
				away = (across - 0.5) ^ 2 + (down - 0.5) ^ 2,
				order = #spots,
			})
		end
	end
	table.sort(spots, function(a: Spot, b: Spot): boolean
		return if a.away == b.away then a.order < b.order else a.away < b.away
	end)
	for _, spot in spots do
		if reaches(spot.point) then
			return spot.point
		end
	end
	return nil
end

local function direction(rect: Rect, area: Rect): Toward?
	local toward: Toward? = nil
	local most = MOVED_PIXELS
	local function consider(name: Toward, beyond: number)
		if beyond > most then
			toward, most = name, beyond
		end
	end
	consider("up", area.y - rect.y)
	consider("down", rect.y + rect.height - area.y - area.height)
	consider("left", area.x - rect.x)
	consider("right", rect.x + rect.width - area.x - area.width)
	return toward
end

local function begin(): Outcome
	return { ok = false, reason = "absent", presses = 0, scrolls = 0, seconds = 0 }
end

local function act(timing: Timing, outcome: Outcome, look: (still: number) -> Ready): Outcome
	local clock, limits = timing.clock, limitsOf(timing)
	local began = clock.now()
	local deadline = began + limits.timeout
	local function finish(reason: Reason): Outcome
		outcome.ok, outcome.reason = reason == "confirmed", reason
		outcome.seconds = clock.now() - began
		return outcome
	end
	local function confirmed(): boolean
		return timing.confirm() == true
	end
	if confirmed() then
		return finish "already_confirmed"
	end
	local reason: Reason = "absent"
	local function await(): (() -> ())?
		while true do
			local ready = look(limits.still)
			reason = ready.reason
			if confirmed() then
				reason = if outcome.presses == 0 then "already_confirmed" else "confirmed"
				return nil
			elseif ready.press ~= nil or clock.now() >= deadline then
				return ready.press
			end
			clock.sleep(limits.poll)
		end
	end
	while outcome.presses < limits.attempts do
		local send = await()
		if send == nil then
			return finish(reason)
		end
		outcome.presses += 1
		send()
		if GuiActivation.awaitCompletion(confirmed, clock.now, clock.sleep, limits.poll, limits.confirm) then
			return finish "confirmed"
		end
	end
	return finish "unconfirmed"
end

local function press(options: PressOptions): Outcome
	local clock, target, pointer = options.timing.clock, options.target, options.pointer
	local seconds = Shape.nonnegativeNumber(options.holdSeconds or 0.05, "control holdSeconds")
	local outcome = begin()
	local rest: Rect? = nil
	local since = 0
	local scrolledFrom: Rect? = nil
	local headed: { [string]: Toward } = {}
	local turns = 0
	return act(options.timing, outcome, function(still: number): Ready
		local seen = target.see()
		if seen == nil or not seen.visible then
			rest = nil
			return { reason = if seen == nil then "absent" else "hidden" }
		end
		local before, now = rest, clock.now()
		if before == nil or not same(before, seen.rect) then
			rest, since = seen.rect, now
			return { reason = "moving" }
		elseif now - since < still then
			return { reason = "moving" }
		elseif not seen.enabled then
			return { reason = "disabled" }
		end
		local point = pick(seen.shown, target.reaches)
		if point ~= nil then
			return {
				reason = "unconfirmed",
				press = function()
					outcome.point = point
					rest = nil
					pointer.press(point, seconds)
				end,
			}
		end
		local area, scroll = seen.scroll, pointer.scroll
		if area ~= nil and scroll ~= nil then
			local toward = direction(seen.rect, area)
			local from = scrolledFrom
			if toward ~= nil and (from == nil or not same(from, seen.rect)) then
				local axis = if toward == "up" or toward == "down" then "y" else "x"
				turns += if (headed[axis] or toward) ~= toward then 1 else 0
				headed[axis] = toward
				if turns <= MAX_TURNS then
					scrolledFrom, rest = seen.rect, nil
					outcome.scrolls += 1
					scroll(area, toward)
				end
			end
		end
		return { reason = if seen.shown == nil then "outside" else "covered" }
	end)
end

local function hold(options: HoldOptions): Outcome
	local clock = options.timing.clock
	local margin = Shape.nonnegativeNumber(options.marginSeconds or 0.2, "control marginSeconds")
	local since: number? = nil
	return act(options.timing, begin(), function(still: number): Ready
		local prompt = options.prompt()
		if prompt == nil or not prompt.shown then
			since = nil
			return { reason = if prompt == nil then "absent" else "hidden" }
		end
		local from = since or clock.now()
		since = from
		if clock.now() - from < still then
			return { reason = "moving" }
		end
		local seconds = Shape.nonnegativeNumber(prompt.holdSeconds, "prompt holdSeconds") + margin
		return {
			reason = "unconfirmed",
			press = function()
				since = nil
				options.press(seconds)
			end,
		}
	end)
end

local function mouse(device: MouseDevice, clock: Wait.Ops): Pointer
	local button, wheel = device.mouse, device.wheel
	if button == nil then
		error("the input device has no mouse", 0)
	end
	return {
		press = function(at: Point, seconds: number)
			Input.press(function(down: boolean)
				button("left", at.x, at.y, down)
			end, clock.sleep, seconds)
		end,
		scroll = if wheel == nil
			then nil
			else function(area: Rect, toward: Toward)
				local delta = if toward == "up" or toward == "left" then 1 else -1
				wheel(area.x + area.width / 2, area.y + area.height / 2, delta)
			end,
	}
end

local function touch(device: TouchDevice, clock: Wait.Ops): Pointer
	local finger = device.finger
	return {
		press = function(at: Point, seconds: number)
			Player.tap(device, at.x, at.y, clock, seconds)
		end,
		scroll = if finger == nil
			then nil
			else function(area: Rect, toward: Toward)
				local sign = if toward == "up" or toward == "left" then 1 else -1
				local across = if toward == "left" or toward == "right" then sign * area.width * SWIPE_REACH else 0
				local down = if toward == "up" or toward == "down" then sign * area.height * SWIPE_REACH else 0
				local x, y = area.x + area.width / 2 - across, area.y + area.height / 2 - down
				Input.press(function(pressed: boolean)
					finger(1, x, y, if pressed then "begin" else "end")
				end, function(seconds: number)
					for _ = 1, SWIPE_STEPS do
						clock.sleep(seconds / SWIPE_STEPS)
						x += 2 * across / SWIPE_STEPS
						y += 2 * down / SWIPE_STEPS
						finger(1, x, y, "move")
					end
				end, SWIPE_SECONDS)
			end,
	}
end

return table.freeze { press = press, hold = hold, mouse = mouse, touch = touch }
