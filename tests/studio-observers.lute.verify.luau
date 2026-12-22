--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local temporary = require "./temporary"
local Scripted = require "./scripted-studio"
local Lute = require "../src/lute"
local Checkpoints = require "../src/lute/studio-checkpoints"

local IDLE, DONE, held = Scripted.IDLE, Scripted.DONE, Scripted.held

local function drive(
	self: Scripted.Fake,
	root: string,
	observers: { Checkpoints.Observer },
	change: ((Checkpoints.Options) -> ())?
): Checkpoints.Outcome
	local options = Scripted.options(self, root, nil)
	options.observers = observers
	if change ~= nil then
		change(options)
	end
	return Checkpoints.drive(Scripted.session(self), options)
end

local function modelOf(self: Scripted.Fake, code: string): string?
	for _, event in self.events do
		if event.label == code then
			return tostring(event.arguments.datamodel_type)
		end
	end
	return nil
end

local function observation(outcome: Checkpoints.Outcome, name: string): Checkpoints.Observation
	for _, record in outcome.observations do
		if record.name == name then
			return record
		end
	end
	error("no observation named " .. name, 0)
end

describe("checkpoint drive observers", function()
	it("installs before the first release and reads at a hold or before Play stops", function(_, context)
		local root = temporary(context, "verify-observers")
		local self = Scripted.fake(root, { held "entry", IDLE, held "exit", DONE })
		self.replies = { ["read frames"] = '{"jumps":0}', ["read ledger"] = "3", ["read exit"] = "open" }
		local outcome = drive(self, root, {
			{ name = "frames", install = "watch frames", read = "read frames" },
			{ name = "ledger", context = "Server", install = "watch ledger", read = "read ledger" },
			{ name = "door", read = "read exit", at = "exit" },
		}, function(options)
			options.result = function(): string
				return "page"
			end
		end)
		expect(outcome.status):toBe "done"
		expect(outcome.warnings):toEqual {}
		expect(Scripted.labels(self)):toEqual {
			"play",
			"poll",
			"return 'verify-observer-ready'",
			"watch frames",
			"watch ledger",
			"screen_capture",
			"release:entry",
			"poll",
			"poll",
			"screen_capture",
			"read exit",
			"release:exit",
			"poll",
			"page",
			"read frames",
			"read ledger",
			"get_console_output",
			"stop play",
		}
		expect({ modelOf(self, "watch frames"), modelOf(self, "watch ledger"), modelOf(self, "read ledger") }):toEqual {
			"Client",
			"Server",
			"Server",
		}
		local frames = observation(outcome, "frames")
		expect({ frames.status, frames.context, frames.text }):toEqual { "read", "Client", '{"jumps":0}' }
		expect(frames.installedAt):toBe(100)
		expect(frames.readAt ~= nil):toBe(true)
		local door = observation(outcome, "door")
		expect({ door.text, door.at, door.installedAt }):toEqual { "open", "exit" }
	end)

	it("keeps the first checkpoint held until every data model answers", function(_, context)
		local root = temporary(context, "verify-observers-late")
		local self = Scripted.fake(root, { held "entry", held "entry", held "entry", DONE })
		local probes = 0
		self.respond = function(code: string, datamodel: string): Lute.StudioExchange?
			if code ~= "return 'verify-observer-ready'" then
				return nil
			end
			expect(datamodel):toBe "Server"
			probes += 1
			return if probes < 3 then { status = "answered", result = Scripted.failure "no Server data model" } else nil
		end
		local outcome = drive(self, root, { { name = "ledger", context = "Server", install = "watch", read = "read" } })
		expect(outcome.status):toBe "done"
		expect(probes):toBe(3)
		local labels = Scripted.labels(self)
		expect(assert(table.find(labels, "watch")) < assert(table.find(labels, "release:entry"))):toBe(true)
		expect(observation(outcome, "ledger").status):toBe "read"
	end)

	it("reports an install that errors and never repeats it or reads after it", function(_, context)
		local root = temporary(context, "verify-observers-install")
		local self = Scripted.fake(root, { held "entry", IDLE, DONE })
		self.errors.watch = "attempt to index nil"
		local outcome = drive(self, root, { { name = "frames", install = "watch", read = "read" } })
		expect(outcome.status):toBe "done"
		local record = observation(outcome, "frames")
		expect({ record.status, record.detail }):toEqual { "failed", "install: attempt to index nil (answered)" }
		expect(outcome.warnings):toEqual { "observer frames: install: attempt to index nil (answered)" }
		local installs = 0
		for _, label in Scripted.labels(self) do
			installs += if label == "watch" then 1 else 0
		end
		expect(installs):toBe(1)
		expect(Scripted.at(self, "read")):toBeNil()
	end)

	it("reports a read that errors and still reads the other observers", function(_, context)
		local root = temporary(context, "verify-observers-read")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.errors["read broken"] = "monitor is gone"
		local outcome = drive(self, root, {
			{ name = "broken", read = "read broken", at = "entry" },
			{ name = "whole", read = "read whole" },
		})
		expect(observation(outcome, "broken").status):toBe "failed"
		expect(observation(outcome, "broken").detail):toBe "read: monitor is gone (answered)"
		expect(observation(outcome, "whole").status):toBe "read"
		expect(Scripted.at(self, "release:entry") ~= nil):toBe(true)
	end)

	it("names an observer whose checkpoint never paused and still reads the rest after a timeout", function(_, context)
		local root = temporary(context, "verify-observers-skipped")
		local self = Scripted.fake(root, { held "entry", IDLE })
		local outcome = drive(self, root, {
			{ name = "door", read = "read exit", at = "exit" },
			{ name = "frames", install = "watch", read = "read frames" },
		})
		expect(outcome.status):toBe "timed_out"
		expect(observation(outcome, "door").status):toBe "skipped"
		expect(observation(outcome, "door").detail):toBe "checkpoint exit did not pause"
		expect(observation(outcome, "frames").status):toBe "read"
	end)

	it("says why nothing was installed when the run ends first", function(_, context)
		local root = temporary(context, "verify-observers-refused")
		local observers: { Checkpoints.Observer } = { { name = "frames", install = "watch", read = "read" } }
		local refused = drive(Scripted.fake(root, { '{"refused":"no route"}' }), root, observers)
		expect(refused.status):toBe "refused"
		expect(refused.observations[1].detail):toBe "the run ended before the observers were installed"

		local unarmed = Scripted.fake(root, { DONE })
		unarmed.errors.arm = "no seat"
		local stopped = drive(unarmed, root, observers, function(options)
			options.arm = "arm"
		end)
		expect(stopped.observations[1].detail):toBe "Play did not start"

		local absent = Scripted.fake(root, { DONE })
		absent.errors["return 'verify-observer-ready'"] = "no Server data model"
		local waited = drive(absent, root, { { name = "ledger", context = "Server", read = "read" } })
		expect(waited.observations[1].status):toBe "skipped"
		expect(waited.observations[1].detail):toContain "Server readiness: no Server data model"
	end)

	it("reads a long observation in pages", function(_, context)
		local root = temporary(context, "verify-observers-pages")
		local self = Scripted.fake(root, { DONE })
		self.replies = { ["1:4"] = "abcd", ["5:4"] = "ef" }
		local outcome = drive(self, root, {
			{
				name = "trace",
				read = function(offset: number, size: number): string
					return ("%d:%d"):format(offset, size)
				end,
			},
		}, function(options)
			options.pageBytes = 4
		end)
		expect(observation(outcome, "trace").text):toBe "abcdef"
	end)

	it("refuses an invalid observer before Play starts", function(_, context)
		local root = temporary(context, "verify-observers-invalid")
		local self = Scripted.fake(root, { DONE })
		local function detail(observers: { Checkpoints.Observer }): string?
			local outcome = drive(self, root, observers)
			expect(outcome.status):toBe "faulted"
			return outcome.detail
		end
		expect(detail { { name = "a b", read = "x" }, { name = "a_b", read = "y" } }):toBe "observer name a_b is used twice"
		expect(detail { { name = "a", context = "Edit", read = "x" } }):toBe "observer a needs the context Client or Server, not Edit"
		expect(detail { { name = "a", read = "x", at = "" } }):toBe "observer a has an empty at, read or install"
		expect(detail { { name = "", read = "x" } }):toBe "observer 1 needs a name"
		expect(Scripted.at(self, "play")):toBeNil()
	end)

	it("marks a checkpoint whose hold ended before the driver released it", function(_, context)
		local root = temporary(context, "verify-late-release")
		local self = Scripted.fake(root, { held "entry", held "exit", DONE })
		self.replies["release:entry"] = "late|entry"
		self.replies["release:exit"] = "released|exit"
		local outcome = Checkpoints.drive(Scripted.session(self), Scripted.options(self, root, nil))
		expect(outcome.status):toBe "done"
		expect(outcome.checkpoints[1].late):toBe(true)
		expect(outcome.checkpoints[2].late):toBe(nil)
		expect(outcome.warnings):toEqual { "checkpoint entry: the hold ended before the driver released it" }
		expect(fs.exists(root .. "/frames/01-entry.png")):toBe(true)
	end)
end)

return nil
