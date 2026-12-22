--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Scenario = require "../src/scenario"
local boot = require "./booted-place"

local Log = Scenario.inputLog

local function console(): (Scenario.Device, { string })
	local calls: { string } = {}
	return {
		key = function(code: string, down: boolean)
			table.insert(calls, ("key %s %s"):format(code, tostring(down)))
		end,
		gamepad = function(button: string, down: boolean)
			table.insert(calls, ("gamepad %s %s"):format(button, tostring(down)))
		end,
		touch = function(x: number, y: number, down: boolean)
			table.insert(calls, ("touch %d,%d %s"):format(x, y, tostring(down)))
		end,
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
		local ok, reason: unknown = pcall(Log.decode, rows[1] .. "\n\n\n" .. rows[2] .. "\nbroken\n", Lute.parse)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "line 5 is not JSON"
		expect(Log.decode(string.gsub(text, "\n", "\r"), Lute.parse)):toEqual(EVENTS)
		local crlf, crlfReason: unknown =
			pcall(Log.decode, rows[1] .. "\r\n\r\n" .. rows[2] .. "\r\nbroken\r\n", Lute.parse)
		expect(crlf):toBe(false)
		expect(tostring(crlfReason)):toContain "line 4 is not JSON"
		local bare, bareReason: unknown = pcall(Log.decode, rows[1] .. "\r" .. rows[2] .. "\rbroken", Lute.parse)
		expect(bare):toBe(false)
		expect(tostring(bareReason)):toContain "line 3 is not JSON"
		expect({ Log.FORMAT, Log.VERSION }):toEqual { "verify-input-log", 1 }
	end)

	it("refuses a missing header, another version and malformed events with the line number", function()
		local header = '{"format":"verify-input-log","version":1}'
		local function refusal(text: string): string
			local ok, reason: unknown = pcall(Log.decode, text, Lute.parse)
			expect(ok):toBe(false)
			return tostring(reason)
		end
		expect(refusal ""):toContain "must start with"
		expect(refusal '{"t":0,"kind":"mark","name":"a"}\n'):toContain "must start with"
		expect(refusal '{"format":"verify-input-log","version":2}\n'):toContain "version 2 is not supported"
		expect(refusal(lines { header, "not json" })):toContain "line 2 is not JSON"
		expect(
			refusal(
				lines { header, '{"t":1,"kind":"key","code":"E","down":true}', '{"t":0.5,"kind":"mark","name":"a"}' }
			)
		):toContain "line 3 goes back in time"
		expect(refusal(lines { header, '{"t":0,"kind":"mouse","down":true}' })):toContain "unknown kind mouse"
		expect(refusal(lines { header, '{"t":0,"kind":"key","down":true}' })):toContain "non-empty code"
		expect(refusal(lines { header, '{"t":0,"kind":"touch","x":1,"down":true}' })):toContain "finite y"
		expect(refusal(lines { header, '{"t":0,"kind":"gamepad","button":"ButtonA"}' })):toContain "boolean down"
		local reversed: { Scenario.InputEvent } =
			{ { t = 2, kind = "mark", name = "a" }, { t = 1, kind = "mark", name = "b" } }
		expect((pcall(Log.encode, reversed, Lute.encode))):toBe(false)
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
			{
				{ t = 0.5, kind = "key", code = "E", down = true },
				{ t = 1, kind = "key", code = "E", down = false },
			},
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
