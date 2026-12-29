--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local Scenario = require "../src/scenario"

local Stage = Scenario.worldStage

type Interface = {
	driver: Scenario.ScreenDriver,
	shown: { [string]: boolean },
	presses: { string },
	react: (name: string, body: () -> ()) -> (),
	now: () -> number,
	clock: Scenario.Clock,
}

local function interface(): Interface
	local now, order, count = 0, {}, 0
	local shown: { [string]: boolean }, presses: { string }, reactions: { [string]: () -> () } = {}, {}, {}
	local clock: Scenario.Clock = {
		now = function(): number
			return now
		end,
		sleep = function(seconds: number)
			now += seconds
		end,
	}
	local function slot(name: string): number
		if order[name] == nil then
			count += 1
			order[name] = count
		end
		return order[name]
	end
	local driver = Scenario.screenDriver.new {
		clock = clock,
		timeoutSeconds = 2,
		confirmSeconds = 1,
		target = function(name: string)
			local rect = { x = slot(name) * 100, y = 0, width = 50, height = 50 }
			return {
				see = function(): Scenario.ControlSeen?
					return if shown[name]
						then { rect = rect, shown = rect, visible = true, enabled = true, scroll = nil }
						else nil
				end,
				reaches = constant(true),
			}
		end,
		pointer = {
			press = function(at: { x: number, y: number })
				for name, index in order do
					if at.x >= index * 100 and at.x <= index * 100 + 50 then
						presses[#presses + 1] = name
						if reactions[name] ~= nil then
							reactions[name]()
						end
					end
				end
			end,
		},
	}
	return {
		driver = driver,
		shown = shown,
		presses = presses,
		clock = clock,
		react = function(name: string, body: () -> ())
			reactions[name] = body
		end,
		now = clock.now,
	}
end

describe("screen driver", function()
	it("opens and closes a screen through its controls", function()
		local ui = interface()
		ui.shown.MenuButton = true
		ui.react("MenuButton", function()
			ui.shown.Menu, ui.shown.Close = true, true
		end)
		ui.react("Close", function()
			ui.shown.Menu = false
		end)
		expect(ui.driver.open("MenuButton", "Menu").reason):toBe "confirmed"
		expect(ui.driver.shown "Menu"):toBe(true)
		expect(ui.driver.close("Close", "Menu").reason):toBe "confirmed"
		expect(ui.driver.open("Missing", "Menu").reason):toBe "absent"
		expect(ui.presses):toEqual { "MenuButton", "Close" }
	end)

	it("reports a control whose press changes nothing", function()
		local ui = interface()
		ui.shown.MenuButton = true
		expect(ui.driver.open("MenuButton", "Menu").reason):toBe "unconfirmed"
		expect(ui.driver.await("Menu", 0.5)):toBe(false)
	end)

	it("waits until a layout stops changing", function()
		local ui = interface()
		expect(ui.driver.settle(function(): string
			return if ui.now() < 0.6 then tostring(ui.now()) else "still"
		end, 0.5)):toBe(true)
		expect(ui.now() >= 1.05):toBe(true)
		expect(ui.driver.settle(function(): string
			return tostring(ui.now())
		end, 0.5, 1)):toBe(false)
	end)

	it("turns pages to the end, and stops at a limit, a dead control or silence", function()
		local ui = interface()
		local page, last = 1, 3
		ui.shown.Continue = true
		ui.react("Continue", function()
			page += 1
		end)
		local function read(): Scenario.ScreenPage
			return { done = page >= last, advance = "Continue", signature = tostring(page) }
		end
		local all = ui.driver.pages(read, 5)
		expect({ all.ok, all.reason, all.turned }):toEqual { true, "done", 2 }
		page = 1
		expect(ui.driver.pages(read, 1).reason):toBe "limit"
		page = 1
		ui.react("Continue", function() end)
		local stuck = ui.driver.pages(read, 5)
		expect({ stuck.reason, stuck.turned }):toEqual { "stuck", 0 }
		expect(ui.driver.pages(function(): Scenario.ScreenPage
			return { done = false, advance = nil, signature = "" }
		end, 5).reason):toBe "timeout"
	end)
end)

describe("world stage", function()
	it("serves declared verbs and refuses others", function()
		local invoke = Stage.serve {
			place = function(player: string, subject: unknown): unknown
				return player .. " at " .. tostring(subject)
			end,
		}
		expect(invoke("one", "place", 7, nil)):toBe "one at 7"
		throws("no verb erase", invoke, "one", "erase", nil, nil)
		throws("no verb 4", invoke, "one", 4, nil, nil)
	end)

	it("reaches conditions in order inside one budget and names the missing one", function()
		local ui = interface()
		local function after(name: string, at: number): Scenario.StageCondition
			return {
				name = name,
				ready = function(): boolean
					return ui.now() >= at
				end,
			}
		end
		local whole = Stage.ready {
			clock = ui.clock,
			timeoutSeconds = 3,
			conditions = { after("server", 1), after("body", 2) },
		}
		expect({ whole.ok, whole.reached }):toEqual { true, { "server", "body" } }
		local partial = Stage.ready {
			clock = ui.clock,
			timeoutSeconds = 3,
			conditions = { after("server", 0), after("body", 99) },
		}
		expect({ partial.ok, partial.missing, partial.reached }):toEqual { false, "body", { "server" } }
		expect(partial.seconds):toBeNear(3, 1e-6)
	end)

	it("guards a body that finishes, fails or stalls", function()
		local ui = interface()
		local cancelled = 0
		local threads: Scenario.StageThreads<thread> = {
			now = ui.now,
			sleep = ui.clock.sleep,
			spawn = function(body: () -> ()): thread
				local running = coroutine.create(body)
				coroutine.resume(running)
				return running
			end,
			cancel = function(running: thread)
				cancelled += 1
				coroutine.close(running)
			end,
			trace = constant "the bridge",
		}
		expect(Stage.guard(threads, 5, function() end).reason):toBe "finished"
		local failed = Stage.guard(threads, 5, function()
			error("no bridge", 0)
		end)
		expect({ failed.ok, failed.reason, failed.detail }):toEqual { false, "failed", "no bridge" }
		local stalled = Stage.guard(threads, 5, function()
			coroutine.yield()
		end)
		expect({ stalled.reason, cancelled }):toEqual { "stalled", 1 }
		expect(stalled.detail):toBe "stalled for 5 seconds at\nthe bridge"
	end)

	it("releases owned work newest first and keeps every failure", function()
		local owner, order = Stage.owner(), {}
		for index = 1, 3 do
			owner.own(function()
				table.insert(order, index)
				if index == 2 then
					error("two broke", 0)
				end
			end)
		end
		expect(owner.close()):toEqual { "two broke" }
		expect(order):toEqual { 3, 2, 1 }
		expect(owner.close()):toEqual {}
		expect(function()
			owner.own(function() end)
		end):toThrow "already closed"
	end)
end)

it("resets owned actors, hooks and metrics between runs and refuses stale cleanup", function()
	local actors, hooks, metrics = 0, 0, 0
	local harness = Stage.harness(function(id, _, scope)
		assert(actors == 0 and hooks == 0 and metrics == 0)
		actors, hooks, metrics = 1, 1, 42
		scope.own(function()
			actors = 0
		end)
		scope.own(function()
			hooks = 0
		end)
		scope.own(function()
			metrics = 0
		end)
		if id == "broken" then
			error "start failed"
		end
	end)
	expect(function()
		harness.start("broken", "visit")
	end):toThrow "start failed"
	expect(harness.reset "broken"):toBe "reset|broken"
	for _, id in { "first", "second" } do
		expect(harness.start(id, "visit")):toBe("started|" .. id)
		expect(function()
			harness.reset "stale"
		end):toThrow "mismatch"
		expect(function()
			harness.start("other", "visit")
		end):toThrow "still active"
		expect(harness.reset(id)):toBe("reset|" .. id)
	end
	expect({ actors, hooks, metrics }):toEqual { 0, 0, 0 }
end)

it("retires a harness when any owned release fails", function()
	local harness = Stage.harness(function(_, _, scope)
		scope.own(function()
			error "actor survived"
		end)
	end)
	harness.start("first", "visit")
	expect(function()
		harness.reset "first"
	end):toThrow "actor survived"
	expect(function()
		harness.start("next", "visit")
	end):toThrow "still active"
end)

return nil
