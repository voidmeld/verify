--!strict

local Test = require "./harness"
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

local function timing(self: Screen, attempts: number?): Scenario.ControlTiming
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
		attempts = attempts,
	}
end

local function press(self: Screen, attempts: number?): Scenario.ControlOutcome
	return Control.press {
		timing = timing(self, attempts),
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
			self.blocked = function(): boolean
				return true
			end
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
		local wheel: { number } = {}
		local mouse = Control.mouse({
			mouse = function() end,
			wheel = function(x: number, y: number, delta: number)
				table.move({ x, y, delta }, 1, 3, #wheel + 1, wheel)
			end,
		}, clock)
		assert(mouse.scroll)(AREA, "down")
		expect(wheel):toEqual { 100, 150, -1 }
		local trace: { { phase: string, y: number } } = {}
		local touch = Control.touch({
			touch = function() end,
			finger = function(_: number, _: number, y: number, phase: string)
				table.insert(trace, { phase = phase, y = math.round(y) })
			end,
		}, clock)
		assert(touch.scroll)(AREA, "down")
		expect(trace[1]):toEqual { phase = "begin", y = 240 }
		expect(trace[#trace]):toEqual { phase = "end", y = 60 }
		expect(Control.touch({ touch = function() end }, clock).scroll):toBe(nil)
		local ok, reason: unknown = pcall(Control.mouse, {}, clock)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "the input device has no mouse"
	end)
end)

return nil
