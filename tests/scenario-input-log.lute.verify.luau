--!strict

local Test = require "./harness"
local throws = require("./brief").throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Scenario = require "../src/scenario"
local boot = require "./booted-place"

local Log = Scenario.inputLog

local function recording(calls: { string }, pattern: string): (...unknown) -> ()
	return function(...: unknown)
		table.insert(calls, pattern:format(...))
	end
end

local function console(): (Scenario.Device, { string })
	local calls: { string } = {}
	return {
		key = recording(calls, "key %s %*"),
		gamepad = recording(calls, "gamepad %s %*"),
		touch = recording(calls, "touch %d,%d %*"),
	},
		calls
end

local function clock(): (Scenario.Clock, { number })
	local now = 10
	local sleeps: { number } = {}
	return {
		now = function(): number
			return now
		end,
		sleep = function(seconds: number)
			table.insert(sleeps, seconds)
			now += seconds
		end,
	},
		sleeps
end

local EVENTS: { Scenario.InputEvent } = {
	{ t = 0, kind = "mark", name = "start" },
	{ t = 0.5, kind = "key", code = "E", down = true },
	{ t = 0.75, kind = "key", code = "E", down = false },
	{ t = 1, kind = "touch", x = 40, y = 60, down = true },
	{ t = 1.25, kind = "touch", x = 40, y = 60, down = false },
	{ t = 2, kind = "gamepad", button = "ButtonA", down = true },
}

local ANALOG: { Scenario.InputEvent } = {
	{ t = 0, kind = "mouse", button = "left", x = 1, y = 2, down = true },
	{ t = 0.1, kind = "move", x = 5, y = 6 },
	{ t = 0.2, kind = "wheel", x = 5, y = 6, delta = -1 },
	{ t = 0.3, kind = "stick", stick = "Thumbstick1", x = 0.5, y = 0 },
	{ t = 0.4, kind = "trigger", trigger = "ButtonR2", value = 0.25 },
	{ t = 0.5, kind = "finger", id = 3, x = 7, y = 8, phase = "begin" },
	{ t = 0.6, kind = "finger", id = 3, x = 9, y = 8, phase = "move" },
	{ t = 0.7, kind = "finger", id = 4, x = 1, y = 1, phase = "begin" },
	{ t = 0.8, kind = "finger", id = 4, x = 1, y = 1, phase = "end" },
}

local function lines(rows: { string }): string
	return table.concat(rows, "\n") .. "\n"
end

describe("scenario input logs", function()
	it("writes a versioned header and one JSON event per line, and reads them back", function()
		local text = Log.encode(EVENTS, Lute.encode)
		local rows = string.split(text, "\n")
		expect(#rows):toBe(8)
		expect(Lute.parse(rows[1])):toEqual { format = "verify-input-log", version = 1 }
		expect(Lute.parse(rows[3])):toEqual { t = 0.5, kind = "key", code = "E", down = true }
		expect(rows[8]):toBe ""
		expect(Log.decode(text, Lute.parse)):toEqual(EVENTS)
		expect(Log.decode(string.gsub(text, "\n", "\r\n\r\n"), Lute.parse)):toEqual(EVENTS)
		throws("line 5 is not JSON", Log.decode, rows[1] .. "\n\n\n" .. rows[2] .. "\nbroken\n", Lute.parse)
		expect(Log.decode(string.gsub(text, "\n", "\r"), Lute.parse)):toEqual(EVENTS)
		throws("line 4 is not JSON", Log.decode, rows[1] .. "\r\n\r\n" .. rows[2] .. "\r\nbroken\r\n", Lute.parse)
		throws("line 3 is not JSON", Log.decode, rows[1] .. "\r" .. rows[2] .. "\rbroken", Lute.parse)
		expect({ Log.FORMAT, Log.VERSION }):toEqual { "verify-input-log", 2 }
	end)

	it("refuses a missing header, another version and malformed events with the line number", function()
		local header = '{"format":"verify-input-log","version":1}'
		local function refused(reason: string, text: string)
			throws(reason, Log.decode, text, Lute.parse)
		end
		refused("must start with", "")
		refused("must start with", '{"t":0,"kind":"mark","name":"a"}\n')
		refused("version 3 is not supported", '{"format":"verify-input-log","version":3}\n')
		refused("is not supported", '{"format":"verify-input-log","version":"1"}\n')
		refused("line 2 is not JSON", lines { header, "not json" })
		refused(
			"line 3 goes back in time",
			lines { header, '{"t":1,"kind":"key","code":"E","down":true}', '{"t":0.5,"kind":"mark","name":"a"}' }
		)
		refused("kind mouse, which needs version 2", lines { header, '{"t":0,"kind":"mouse","down":true}' })
		refused("unknown kind pedal", lines { header, '{"t":0,"kind":"pedal","down":true}' })
		refused("non-empty code", lines { header, '{"t":0,"kind":"key","down":true}' })
		refused("finite y", lines { header, '{"t":0,"kind":"touch","x":1,"down":true}' })
		refused("boolean down", lines { header, '{"t":0,"kind":"gamepad","button":"ButtonA"}' })
		local reversed: { Scenario.InputEvent } =
			{ { t = 2, kind = "mark", name = "a" }, { t = 1, kind = "mark", name = "b" } }
		expect((pcall(Log.encode, reversed, Lute.encode))):toBe(false)
	end)

	it("reads version 1 logs unchanged and writes version 2 only when an event needs it", function()
		local first = '{"format":"verify-input-log","version":1}\n{"t":0,"kind":"touch","x":1,"y":2,"down":true}\n'
		local events = Log.decode(first, Lute.parse)
		expect(events):toEqual { { t = 0, kind = "touch", x = 1, y = 2, down = true } }
		expect(Lute.parse(string.split(Log.encode(events, Lute.encode), "\n")[1])):toEqual {
			format = "verify-input-log",
			version = 1,
		}
		local text = Log.encode(ANALOG, Lute.encode)
		expect(Lute.parse(string.split(text, "\n")[1])):toEqual { format = "verify-input-log", version = 2 }
		expect(Log.decode(text, Lute.parse)):toEqual(ANALOG)
	end)

	it("refuses malformed version 2 events with the line number", function()
		local header = '{"format":"verify-input-log","version":2}'
		local function refused(reason: string, row: string)
			throws(reason, Log.decode, lines { header, row }, Lute.parse)
		end
		refused("line 2 needs a button", '{"t":0,"kind":"mouse","button":"side","x":1,"y":1,"down":true}')
		refused("finite y", '{"t":0,"kind":"move","x":1}')
		refused("nonzero delta", '{"t":0,"kind":"wheel","x":1,"y":1,"delta":0}')
		refused("needs x from -1 to 1", '{"t":0,"kind":"stick","stick":"Thumbstick1","x":2,"y":0}')
		refused("needs value from 0 to 1", '{"t":0,"kind":"trigger","trigger":"ButtonR2","value":-1}')
		refused("nonnegative whole id", '{"t":0,"kind":"finger","id":0.5,"x":1,"y":1,"phase":"begin"}')
		refused("needs a phase", '{"t":0,"kind":"finger","id":1,"x":1,"y":1,"phase":"hover"}')
	end)

	it("replays mouse, analog and finger events, and rests whatever the log left active", function()
		local device, calls = console()
		local full: Scenario.Device = {
			key = device.key,
			gamepad = device.gamepad,
			touch = device.touch,
			mouse = recording(calls, "mouse %s %d,%d %*"),
			move = recording(calls, "move %d,%d"),
			wheel = recording(calls, "wheel %d,%d %d"),
			stick = recording(calls, "stick %s %g,%g"),
			trigger = recording(calls, "trigger %s %g"),
			finger = recording(calls, "finger %d %d,%d %s"),
		}
		local time = clock()
		local replay = Log.replay(ANALOG, full, time)
		expect(calls):toEqual {
			"mouse left 1,2 true",
			"move 5,6",
			"wheel 5,6 -1",
			"stick Thumbstick1 0.5,0",
			"trigger ButtonR2 0.25",
			"finger 3 7,8 begin",
			"finger 3 9,8 move",
			"finger 4 1,1 begin",
			"finger 4 1,1 end",
			"finger 3 9,8 end",
			"trigger ButtonR2 0",
			"stick Thumbstick1 0,0",
			"mouse left 5,6 false",
		}
		expect(replay.released):toEqual { "finger:3", "trigger:ButtonR2", "stick:Thumbstick1", "mouse:left" }

		table.clear(calls)
		local recorder = Log.recorder(full, clock().now)
		local again = clock()
		Log.replay(ANALOG, recorder.device, again)
		expect(#recorder.events()):toBe(#ANALOG + 4)
		local limited = Log.recorder(device, clock().now).device
		expect(limited.mouse):toBe(nil)
		table.clear(calls)
		local ok, reason: unknown = pcall(Log.replay, ANALOG, limited, clock(), nil)
		expect(ok):toBe(false)
		expect(tostring(reason)):toBe "input log event 1 needs a device with mouse"
		expect(calls):toEqual {}
	end)

	it("replays each event at its time and releases what the log left held", function()
		local device, calls = console()
		local time, sleeps = clock()
		local marks: { string } = {}
		local replay = Log.replay(EVENTS, device, time, {
			onMark = function(name: string, t: number)
				table.insert(marks, name .. "@" .. t)
			end,
		})
		expect(calls):toEqual {
			"key E true",
			"key E false",
			"touch 40,60 true",
			"touch 40,60 false",
			"gamepad ButtonA true",
			"gamepad ButtonA false",
		}
		expect(sleeps):toEqual { 0.5, 0.25, 0.25, 0.25, 0.75 }
		expect(marks):toEqual { "start@0" }
		expect({ replay.dispatched, replay.seconds }):toEqual { 6, 2 }
		expect(replay.released):toEqual { "gamepad:ButtonA" }
		expect(replay.marks):toEqual { "start" }

		local fastTime, fastSleeps = clock()
		expect(Log.replay(EVENTS, device, fastTime, { speed = 2 }).seconds):toBe(1)
		expect(fastSleeps[1]):toBe(0.25)
		local stopped: Scenario.InputReplayOptions = { speed = 0 }
		expect((pcall(Log.replay, EVENTS, device, fastTime, stopped))):toBe(false)
	end)

	it("releases held inputs in reverse order when the device raises and keeps the first error", function()
		local device, calls = console()
		local broken: Scenario.Device = {
			key = device.key,
			gamepad = device.gamepad,
			touch = function(_x: number, _y: number, down: boolean)
				if down then
					error("touch surface lost", 0)
				end
				table.insert(calls, "touch released")
			end,
		}
		local time = clock()
		local events: { Scenario.InputEvent } = {
			{ t = 0, kind = "key", code = "W", down = true },
			{ t = 0.1, kind = "gamepad", button = "ButtonX", down = true },
			{ t = 0.2, kind = "touch", x = 1, y = 2, down = true },
			{ t = 0.3, kind = "key", code = "W", down = false },
		}
		local ok, reason: unknown = pcall(Log.replay, events, broken, time, nil)
		expect(ok):toBe(false)
		expect(tostring(reason)):toBe "touch surface lost"
		expect(calls):toEqual { "key W true", "gamepad ButtonX true", "gamepad ButtonX false", "key W false" }
	end)

	it("records the inputs a scenario sends so a replay repeats them", function()
		local device, calls = console()
		local time = clock()
		local recorder = Log.recorder(device, time.now)
		Scenario.player.keyboard(recorder.device, "E", time, 0.25)
		recorder.mark "opened"
		Scenario.player.tap(recorder.device, 12, 34, time, 0.1)
		Scenario.player.gamepad(recorder.device, "ButtonA", time, 0.05)
		local recorded = recorder.events()
		expect(#recorded):toBe(7)
		expect(recorded[2]):toEqual { t = 0.25, kind = "key", code = "E", down = false }
		expect(recorded[3]):toEqual { t = 0.25, kind = "mark", name = "opened" }
		local first = table.clone(calls)
		table.clear(calls)
		local replay = Log.replay(Log.decode(Log.encode(recorded, Lute.encode), Lute.parse), device, clock(), nil)
		expect(calls):toEqual(first)
		expect(replay.released):toEqual {}
		expect(replay.seconds):toBeNear(0.4, 1e-9)
	end)

	it("replays a log into a booted place on the place clock", function(own)
		local view = boot(own, {
			["listener.server.luau"] = [[
				local event = Instance.new("BindableEvent")
				event.Name = "Input"
				local log = Instance.new("StringValue")
				log.Name = "Log"
				log.Parent = event
				event.Event:Connect(function(code, down)
					log.Value ..= string.format("%s:%s@%.2f;", code, tostring(down), time())
				end)
				event.Parent = game:GetService("ReplicatedStorage")
			]],
		}, {
			ServerScriptService = {
				["$className"] = "ServerScriptService",
				Listener = { ["$path"] = "listener.server.luau" },
			},
		})
		local environment = view.engine.environment
		local event = assert(view.engine.service("ReplicatedStorage"):FindFirstChild "Input")
		local device, calls = console()
		device.key = function(code: string, down: boolean)
			environment.method(event, "Fire")(event, code, down)
		end
		local startedAt = environment.scheduler.clock()
		local replay = Log.replay(
			{ { t = 0.5, kind = "key", code = "E", down = true }, { t = 1, kind = "key", code = "E", down = false } },
			device,
			{
				now = environment.scheduler.clock,
				sleep = function(seconds: number)
					view.runtime.step(seconds)
				end,
			},
			nil
		)
		view.runtime.step(0)
		expect(replay.dispatched):toBe(2)
		expect(#calls):toBe(0)
		local log = assert(event:FindFirstChild "Log")
		expect(log.Value):toBe(("E:true@%.2f;E:false@%.2f;"):format(startedAt + 0.5, startedAt + 1))
	end)
end)

return nil
