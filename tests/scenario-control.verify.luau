--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect

local Scenario = require "../src/scenario"

local Control = Scenario.control

type Screen = {
	time: number,
	seen: Scenario.ControlSeen?,
	blocked: (x: number, y: number) -> boolean,
	pressed: { { x: number, y: number, seconds: number } },
	scrolled: { string },
	effect: boolean,
	onScroll: (toward: string) -> (),
	onPress: () -> (),
	onSleep: () -> (),
}

local AREA: Scenario.ControlRect = { x = 0, y = 0, width = 200, height = 300 }

local function rect(x: number, y: number, width: number, height: number): Scenario.ControlRect
	return { x = x, y = y, width = width, height = height }
end

local function at(y: number): Scenario.ControlSeen
	local top, bottom = math.max(y, 0), math.min(y + 40, 300)
	return {
		rect = rect(20, y, 100, 40),
		shown = if bottom > top then rect(20, top, 100, bottom - top) else nil,
		visible = true,
		enabled = true,
		scroll = AREA,
	}
end

local function screen(seen: Scenario.ControlSeen?): Screen
	local self: Screen
	self = {
		time = 0,
		seen = seen,
		blocked = function(): boolean
			return false
		end,
		pressed = {},
		scrolled = {},
		effect = false,
		onScroll = function() end,
		onPress = function()
			self.effect = true
		end,
		onSleep = function() end,
	}
	return self
end

local function timing(self: Screen, attempts: number?, stillSeconds: number?): Scenario.ControlTiming
	return {
		clock = {
			now = function(): number
				return self.time
			end,
			sleep = function(seconds: number)
				self.time += seconds
				self.onSleep()
			end,
		},
		confirm = function(): boolean
			return self.effect
		end,
		timeoutSeconds = 5,
		confirmSeconds = 1,
		stillSeconds = stillSeconds,
		attempts = attempts,
	}
end

local function press(self: Screen, attempts: number?, stillSeconds: number?): Scenario.ControlOutcome
	return Control.press {
		timing = timing(self, attempts, stillSeconds),
		target = {
			see = function(): Scenario.ControlSeen?
				return self.seen
			end,
			reaches = function(point): boolean
				return not self.blocked(point.x, point.y)
			end,
		},
		pointer = {
			press = function(point, seconds: number)
				table.insert(self.pressed, { x = point.x, y = point.y, seconds = seconds })
				self.onPress()
			end,
			scroll = function(_, toward: string)
				table.insert(self.scrolled, toward)
				self.onScroll(toward)
			end,
		},
	}
end

describe("using a control", function()
	it("presses the center of a still control once and confirms the effect", function()
		local self = screen(at(100))
		local outcome = press(self)
		expect({ outcome.ok, outcome.reason, outcome.presses, outcome.scrolls }):toEqual { true, "confirmed", 1, 0 }
		expect(self.pressed):toEqual { { x = 70, y = 120, seconds = 0.05 } }
		expect(outcome.point):toEqual { x = 70, y = 120 }
	end)

	it("waits for the control to stop moving, and says so when it never does", function()
		local self = screen(at(100))
		local y = 100
		self.onSleep = function()
			if y < 140 then
				y += 10
				self.seen = at(y)
			end
		end
		expect(press(self).ok):toBe(true)
		expect(self.pressed[1].y):toBe(160)
		local drifting = screen(at(100))
		local place = 0
		drifting.onSleep = function()
			place = (place + 5) % 200
			drifting.seen = at(place)
		end
		local outcome = press(drifting)
		expect({ outcome.ok, outcome.reason, outcome.presses }):toEqual { false, "moving", 0 }
	end)

	it("presses only after the control was still for the rest time", function()
		for _, still in { 0.1, 0.5 } do
			local self = screen(at(100))
			local pressedAt = 0
			self.onPress = function()
				pressedAt, self.effect = self.time, true
			end
			self.onSleep = function()
				if self.time < 0.32 then
					self.seen = at(100 + self.time * 100)
				end
			end
			expect(press(self, 1, if still == 0.1 then nil else still).ok):toBe(true)
			expect(pressedAt >= 0.299 + still and pressedAt < 0.36 + still):toBe(true)
		end
	end)

	it("presses the nearest free point of a control that something covers in part", function()
		local self = screen(at(100))
		self.blocked = function(x: number): boolean
			return x < 90
		end
		expect(press(self).ok):toBe(true)
		expect({ self.pressed[1].x, self.pressed[1].y }):toEqual { 95, 120 }
	end)

	it("never presses a control that is covered, hidden, disabled or absent", function()
		local function reasonOf(change: (Screen) -> ()): string
			local self = screen(at(100))
			change(self)
			local outcome = press(self)
			expect(outcome.ok):toBe(false)
			expect(#self.pressed):toBe(0)
			expect(outcome.seconds >= 5):toBe(true)
			return outcome.reason
		end
		expect(reasonOf(function(self)
			self.blocked = constant(true)
		end)):toBe "covered"
		expect(reasonOf(function(self)
			self.seen = { rect = rect(0, 0, 9, 9), shown = nil, visible = false, enabled = true }
		end)):toBe "hidden"
		expect(reasonOf(function(self)
			self.seen = { rect = rect(0, 0, 9, 9), shown = rect(0, 0, 9, 9), visible = true, enabled = false }
		end)):toBe "disabled"
		expect(reasonOf(function(self)
			self.seen = { rect = rect(0, 400, 9, 9), shown = nil, visible = true, enabled = true }
		end)):toBe "outside"
		expect(reasonOf(function(self)
			self.seen = nil
		end)):toBe "absent"
	end)

	it("scrolls toward a control that is outside its area", function()
		local self = screen(at(700))
		local y = 700
		self.onScroll = function(toward: string)
			y += if toward == "down" then -150 else 150
			self.seen = at(y)
		end
		local outcome = press(self)
		expect(outcome.ok):toBe(true)
		expect(self.scrolled):toEqual { "down", "down", "down" }
		expect(outcome.scrolls):toBe(3)
		local above = screen(at(-200))
		local top = -200
		above.onScroll = function()
			top += 150
			above.seen = at(top)
		end
		expect(press(above).ok):toBe(true)
		expect(above.scrolled):toEqual { "up", "up" }
	end)

	it("turns back once after it scrolled too far, but not back and forth over a control it cannot show", function()
		local far = screen(at(700))
		local y = 700
		far.onScroll = function(toward: string)
			y += if toward == "down" then -380 else 130
			far.seen = at(y)
		end
		expect(press(far).ok):toBe(true)
		expect(far.scrolled):toEqual { "down", "down", "up" }

		local tall = screen(nil)
		local top = -50
		local function show()
			tall.seen = { rect = rect(20, top, 100, 400), shown = AREA, visible = true, enabled = true, scroll = AREA }
		end
		tall.onScroll = function(toward: string)
			top += if toward == "down" then -40 else 40
			show()
		end
		tall.blocked = constant(true)
		show()
		local outcome = press(tall)
		expect({ outcome.ok, outcome.reason, outcome.presses }):toEqual { false, "covered", 0 }
		expect(outcome.scrolls <= 3):toBe(true)
	end)

	it("stops scrolling when a scroll moves nothing", function()
		local self = screen(at(700))
		local outcome = press(self)
		expect({ outcome.ok, outcome.reason, outcome.scrolls }):toEqual { false, "outside", 1 }
	end)

	it("reports a press without an effect, and presses again only when told to", function()
		local self = screen(at(100))
		self.onPress = function() end
		local once = press(self)
		expect({ once.ok, once.reason, once.presses }):toEqual { false, "unconfirmed", 1 }
		self.onPress = function()
			self.effect = #self.pressed == 3
		end
		local again = press(self, 2)
		expect({ again.ok, again.presses }):toEqual { true, 2 }
	end)

	it("does not press when the effect is there before the press", function()
		local self = screen(at(100))
		self.effect = true
		local outcome = press(self)
		expect({ outcome.ok, outcome.reason, #self.pressed }):toEqual { false, "already_confirmed", 0 }
	end)

	it("does not press when the effect came by itself while it waited for the control", function()
		local self = screen(nil)
		self.onSleep = function()
			if self.time >= 1 then
				self.effect, self.seen = true, at(100)
			end
		end
		local outcome = press(self)
		expect({ outcome.ok, outcome.reason, outcome.presses, #self.pressed }):toEqual {
			false,
			"already_confirmed",
			0,
			0,
		}
		local settling = screen(at(100))
		settling.blocked = function(): boolean
			settling.effect = true
			return false
		end
		expect(press(settling).reason):toBe "already_confirmed"
		expect(#settling.pressed):toBe(0)
	end)

	it("confirms a press whose effect came late without a second press", function()
		for _, stays in { true, false } do
			local self = screen(at(100))
			local due = math.huge
			self.onPress = function()
				due = self.time + 1.02
			end
			self.onSleep = function()
				if self.time >= due then
					self.effect = true
					self.seen = if stays then self.seen else nil
				end
			end
			local outcome = press(self, 2)
			expect({ outcome.ok, outcome.reason, outcome.presses, #self.pressed }):toEqual { true, "confirmed", 1, 1 }
		end
	end)
end)

describe("holding a prompt", function()
	local function hold(self: Screen, prompt: () -> Scenario.ControlPrompt?): (Scenario.ControlOutcome, { number })
		local held: { number } = {}
		local outcome = Control.hold {
			timing = timing(self),
			prompt = prompt,
			press = function(seconds: number)
				table.insert(held, seconds)
				self.time += seconds
				self.effect = seconds >= 1.5
			end,
		}
		return outcome, held
	end

	it("waits for the prompt and holds it longer than its duration", function()
		local self = screen(nil)
		local outcome, held = hold(self, function(): Scenario.ControlPrompt?
			return if self.time < 1 then nil else { shown = true, holdSeconds = 1.5 }
		end)
		expect({ outcome.ok, outcome.presses }):toEqual { true, 1 }
		expect(held):toEqual { 1.7 }
	end)

	it("never holds a prompt that is not shown", function()
		local outcome, held = hold(screen(nil), function(): Scenario.ControlPrompt?
			return { shown = false, holdSeconds = 1.5 }
		end)
		expect({ outcome.reason, #held }):toEqual { "hidden", 0 }
	end)

	it("never holds a prompt whose effect came by itself while it waited", function()
		local self = screen(nil)
		local outcome, held = hold(self, function(): Scenario.ControlPrompt?
			self.effect = self.time >= 1
			return if self.effect then { shown = true, holdSeconds = 1.5 } else nil
		end)
		expect({ outcome.ok, outcome.reason, outcome.presses, #held }):toEqual { false, "already_confirmed", 0, 0 }
	end)
end)

describe("pointers for controls", function()
	it("presses the point it was given with a button or a finger for the time it was given", function()
		local time = 0
		local clock: Scenario.Clock = {
			now = function(): number
				return time
			end,
			sleep = function(seconds: number)
				time += seconds
			end,
		}
		local events: { unknown } = {}
		Control.mouse({
			mouse = function(button: string, x: number, y: number, down: boolean)
				table.insert(events, { button, x, y, down, time })
			end,
		}, clock).press({ x = 30, y = 70 }, 0.5)
		Control.touch({
			touch = function(x: number, y: number, down: boolean)
				table.insert(events, { x, y, down, time })
			end,
		}, clock).press({ x = 30, y = 70 }, 0.5)
		expect(events):toEqual {
			{ "left", 30, 70, true, 0 },
			{ "left", 30, 70, false, 0.5 },
			{ 30, 70, true, 0.5 },
			{ 30, 70, false, 1 },
		}
	end)

	it("scrolls a mouse wheel at the middle of the area and swipes a finger against the direction", function()
		local time = 0
		local clock: Scenario.Clock = {
			now = function(): number
				return time
			end,
			sleep = function(seconds: number)
				time += seconds
			end,
		}
		local area = rect(10, 20, 200, 300)
		local wheel: { number } = {}
		local mouse = Control.mouse({
			mouse = function() end,
			wheel = function(x: number, y: number, delta: number)
				table.move({ x, y, delta }, 1, 3, #wheel + 1, wheel)
			end,
		}, clock)
		local trace: { { phase: string, x: number, y: number } } = {}
		local touch = Control.touch({
			touch = function() end,
			finger = function(_: number, x: number, y: number, phase: string)
				table.insert(trace, { phase = phase, x = math.round(x), y = math.round(y) })
			end,
		}, clock)
		local directions: { { toward: "up" | "down" | "left" | "right", delta: number, from: { number }, to: { number } } } =
			{
				{ toward = "down", delta = -1, from = { 110, 260 }, to = { 110, 80 } },
				{ toward = "up", delta = 1, from = { 110, 80 }, to = { 110, 260 } },
				{ toward = "right", delta = -1, from = { 170, 170 }, to = { 50, 170 } },
				{ toward = "left", delta = 1, from = { 50, 170 }, to = { 170, 170 } },
			}
		for _, case in directions do
			table.clear(wheel)
			table.clear(trace)
			assert(mouse.scroll)(area, case.toward)
			assert(touch.scroll)(area, case.toward)
			expect(wheel):toEqual { 110, 170, case.delta }
			expect(trace[1]):toEqual { phase = "begin", x = case.from[1], y = case.from[2] }
			expect(trace[#trace]):toEqual { phase = "end", x = case.to[1], y = case.to[2] }
		end
		expect(Control.touch({ touch = function() end }, clock).scroll):toBe(nil)
		local none: Scenario.ControlMouseDevice = {}
		local ok, reason: unknown = pcall(Control.mouse, none, clock)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "the input device has no mouse"
	end)
end)

return nil
