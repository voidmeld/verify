--!strict

local ControlTarget = require "../core/control-target"
local GuiActivation = require "./gui-activation"
local Player = require "./player"
local Shape = require "../core/shape"
local Wait = require "../core/wait"

export type Point = ControlTarget.Point
export type Rect = ControlTarget.Rect
export type Seen = ControlTarget.Seen
export type Target = ControlTarget.Target
export type Toward = "up" | "down" | "left" | "right"
export type Pointer = {
	read press: (at: Point, seconds: number) -> (),
	read scroll: ((area: Rect, toward: Toward) -> ())?,
}
export type MouseDevice = {
	read mouse: ((Player.Button, number, number, boolean) -> ())?,
	read wheel: ((number, number, number) -> ())?,
}
export type TouchDevice = {
	read touch: (number, number, boolean) -> (),
	read finger: ((number, number, number, Player.Phase) -> ())?,
}
export type Prompt = { read shown: boolean, read holdSeconds: number }
export type Pace = {
	read clock: Wait.Ops,
	read timeoutSeconds: number?,
	read confirmSeconds: number?,
	read pollSeconds: number?,
	read attempts: number?,
}
export type Timing = Pace & { read confirm: () -> boolean, read stillSeconds: number? }
export type PressOptions =
	{ read target: Target, read pointer: Pointer, read timing: Timing, read holdSeconds: number? }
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
export type Outcome = { ok: boolean, reason: Reason, point: Point?, presses: number, scrolls: number, seconds: number }

type Ready = { reason: Reason, press: (() -> ())? }
type Spot = { across: number, down: number, away: number, order: number }

local SPOTS: { Spot } = {}
for _, down in { 0.5, 0.25, 0.75, 0.1, 0.9 } do
	for _, across in { 0.5, 0.25, 0.75, 0.1, 0.9 } do
		SPOTS[#SPOTS + 1] =
			{ across = across, down = down, away = (across - 0.5) ^ 2 + (down - 0.5) ^ 2, order = #SPOTS }
	end
end
table.sort(SPOTS, function(a: Spot, b: Spot): boolean
	return if a.away == b.away then a.order < b.order else a.away < b.away
end)

local function same(a: Rect, b: Rect): boolean
	return math.abs(a.x - b.x) <= 0.5
		and math.abs(a.y - b.y) <= 0.5
		and math.abs(a.width - b.width) <= 0.5
		and math.abs(a.height - b.height) <= 0.5
end

local function pick(shown: Rect?, reaches: (Point) -> boolean): Point?
	if shown == nil or not (shown.width > 0 and shown.height > 0) then
		return nil
	end
	for _, spot in SPOTS do
		local pt: Point = { x = shown.x + shown.width * spot.across, y = shown.y + shown.height * spot.down }
		if reaches(pt) then
			return pt
		end
	end
	return nil
end

local function direction(r: Rect, a: Rect): Toward?
	local toward: Toward?, most = nil, 0.5
	local u, d, l, ri = a.y - r.y, r.y + r.height - a.y - a.height, a.x - r.x, r.x + r.width - a.x - a.width
	if u > most then
		toward, most = "up", u
	end
	if d > most then
		toward, most = "down", d
	end
	if l > most then
		toward, most = "left", l
	end
	return if ri > most then "right" else toward
end

local function act(timing: Timing, look: (still: number, outcome: Outcome) -> Ready): Outcome
	local clock = timing.clock
	local timeout = Shape.nonnegativeNumber(timing.timeoutSeconds or 10, "control timeoutSeconds")
	local confirmSec = Shape.nonnegativeNumber(timing.confirmSeconds or 3, "control confirmSeconds")
	local still = Shape.nonnegativeNumber(timing.stillSeconds or 0.1, "control stillSeconds")
	local poll = Shape.nonnegativeNumber(timing.pollSeconds or 0.05, "control pollSeconds")
	local attempts = timing.attempts or 1
	assert(poll > 0, "control pollSeconds must be positive")
	assert(attempts >= 1 and attempts % 1 == 0, "control attempts must be a positive whole number")
	local outcome: Outcome = { ok = false, reason = "absent", presses = 0, scrolls = 0, seconds = 0 }
	local began = clock.now()
	local deadline = began + timeout
	local function finish(reason: Reason): Outcome
		outcome.ok, outcome.reason, outcome.seconds = reason == "confirmed", reason, clock.now() - began
		return outcome
	end
	local function confirmed(): boolean
		return timing.confirm() == true
	end
	if confirmed() then
		return finish "already_confirmed"
	end
	local reason: Reason = "absent"
	while outcome.presses < attempts do
		local send: (() -> ())? = nil
		while true do
			local ready = look(still, outcome)
			reason = ready.reason
			if confirmed() then
				reason = if outcome.presses == 0 then "already_confirmed" else "confirmed"
				break
			elseif ready.press ~= nil or clock.now() >= deadline then
				send = ready.press
				break
			end
			clock.sleep(poll)
		end
		if send == nil then
			return finish(reason)
		end
		outcome.presses += 1
		send()
		if GuiActivation.awaitCompletion(confirmed, clock.now, clock.sleep, poll, confirmSec) then
			return finish "confirmed"
		end
	end
	return finish "unconfirmed"
end

local function press(options: PressOptions): Outcome
	local clock, target, pointer = options.timing.clock, options.target, options.pointer
	local seconds = Shape.nonnegativeNumber(options.holdSeconds or 0.05, "control holdSeconds")
	local rest: Rect?, scrolledFrom: Rect?, since, turns = nil, nil, 0, 0
	local headed: { [string]: Toward } = {}
	return act(options.timing, function(still: number, outcome: Outcome): Ready
		local seen = target.see()
		if seen == nil or not seen.visible then
			rest = nil
			return { reason = if seen == nil then "absent" else "hidden" }
		end
		local now = clock.now()
		if rest == nil or not same(rest, seen.rect) then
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
					outcome.point, rest = point, nil
					pointer.press(point, seconds)
				end,
			}
		end
		local area, scroll = seen.scroll, pointer.scroll
		if area ~= nil and scroll ~= nil then
			local toward = direction(seen.rect, area)
			if toward ~= nil and (scrolledFrom == nil or not same(scrolledFrom, seen.rect)) then
				local axis = if toward == "up" or toward == "down" then "y" else "x"
				turns += if (headed[axis] or toward) ~= toward then 1 else 0
				headed[axis] = toward
				if turns <= 1 then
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
	return act(options.timing, function(still: number): Ready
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
	if device.mouse == nil then
		error("the input device has no mouse", 0)
	end
	local wheel = device.wheel
	return {
		press = function(at: Point, seconds: number)
			Player.click(device, "left", at, clock, seconds)
		end,
		scroll = wheel and function(area: Rect, toward: Toward)
			wheel(
				area.x + area.width / 2,
				area.y + area.height / 2,
				if toward == "up" or toward == "left" then 1 else -1
			)
		end,
	}
end

local function touch(device: TouchDevice, clock: Wait.Ops): Pointer
	local finger = device.finger
	return {
		press = function(at: Point, seconds: number)
			Player.tap(device, at.x, at.y, clock, seconds)
		end,
		scroll = finger and function(area: Rect, toward: Toward)
			local s = if toward == "up" or toward == "left" then 1 else -1
			local ax = if toward == "left" or toward == "right" then s * area.width * 0.3 else 0
			local ay = if toward == "up" or toward == "down" then s * area.height * 0.3 else 0
			local cx, cy = area.x + area.width / 2, area.y + area.height / 2
			Player.swipe(device, { x = cx - ax, y = cy - ay }, { x = cx + ax, y = cy + ay }, clock, 0.3, 8)
		end,
	}
end

return table.freeze { press = press, hold = hold, mouse = mouse, touch = touch }
