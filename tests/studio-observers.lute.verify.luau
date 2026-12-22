--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local temporary = require "./temporary"
local Scripted = require "./scripted-studio"
local Lute = require "../src/lute"
local Checkpoints = require "../src/lute/studio-checkpoints"

local IDLE, DONE, LOST = Scripted.IDLE, Scripted.DONE, Scripted.LOST
local held, passed = Scripted.held, Scripted.passed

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
		expect(detail { { name = "a b", read = "x" }, { name = "a_b", read = "y" } }):toBe "observer name a_b is used twice, ignoring case"
		expect(detail { { name = "HUD", read = "x" }, { name = "hud", read = "y" } }):toBe "observer name hud is used twice, ignoring case"
		expect(detail { { name = "a", context = "Edit", read = "x" } }):toBe "observer a needs the context Client or Server, not Edit"
		expect(detail { { name = "a", read = "x", at = "" } }):toBe "observer a has an empty at, read or install"
		expect(detail { { name = "", read = "x" } }):toBe "observer 1 needs a name"
		local decoded: { Checkpoints.Observer } = {}
		Lute.chunk.load(
			"table.insert(observers, { name = 'a' })",
			{ environment = { table = table, observers = decoded } }
		)()
		expect(detail(decoded)):toBe "observer a needs a read, as Luau text or a page function"
		expect(Scripted.at(self, "play")):toBeNil()
	end)

	it("asks an install again until it is ready and holds the first checkpoint until then", function(_, context)
		local root = temporary(context, "verify-observers-ask-again")
		local entry = held "entry"
		local self = Scripted.fake(root, { entry, entry, entry, entry, entry, DONE })
		self.replies = { ["read frames"] = "3", ["read clock"] = "9" }
		local answers = { "not_ready", "not_ready|no character yet", "not_ready\n", " not_ready | later " }
		self.respond = function(code: string): Lute.StudioExchange?
			local answer = if code == "watch frames" then table.remove(answers, 1) else nil
			return if answer ~= nil then { status = "answered", result = Scripted.text(answer) } else nil
		end
		local outcome = drive(self, root, {
			{ name = "frames", install = "watch frames", read = "read frames" },
			{ name = "clock", install = "watch clock", read = "read clock" },
		})
		expect(outcome.status):toBe "done"
		expect(outcome.warnings):toEqual {}
		local installs: { [string]: number } = {}
		for _, event in self.events do
			installs[event.label] = (installs[event.label] or 0) + 1
		end
		expect({ installs["watch frames"], installs["watch clock"] }):toEqual { 5, 1 }
		expect(assert(Scripted.at(self, "screen_capture")) >= assert(observation(outcome, "frames").installedAt)):toBe(
			true
		)
		expect(observation(outcome, "frames").text):toBe "3"
	end)

	it("fails an install that is never ready with its last reason", function(_, context)
		local root = temporary(context, "verify-observers-never-ready")
		local cases: { { states: { string }, status: string, detail: string?, observed: string } } = {
			{
				states = { held "entry" },
				status = "timed_out",
				detail = "the scenario did not finish before its deadline; last observer frames: install: it was not ready: no character",
				observed = "install: the run ended while it was not ready: no character",
			},
			{
				states = { held "entry", passed "entry", DONE },
				status = "done",
				observed = "install: the hold at entry had ended while it was not ready: no character",
			},
		}
		for _, case in cases do
			local self = Scripted.fake(root, case.states)
			self.replies = { watch = "not_ready|no character" }
			local outcome = drive(self, root, { { name = "frames", install = "watch", read = "read frames" } })
			expect({ outcome.status, outcome.detail }):toEqual { case.status, case.detail }
			local record = observation(outcome, "frames")
			expect({ record.status, record.detail }):toEqual { "failed", case.observed }
			expect(Scripted.at(self, "read frames")):toBeNil()
		end
	end)

	it("fails an install that comes after the first hold or after the scenario finished", function(_, context)
		local root = temporary(context, "verify-observers-too-late")
		local observers: { Checkpoints.Observer } = {
			{ name = "frames", install = "watch", read = "read frames" },
			{ name = "clock", read = "read clock" },
		}
		local cases = {
			{ states = { passed "entry", DONE }, detail = "install: the hold at entry had ended" },
			{ states = { DONE }, detail = "install: the scenario had finished" },
		}
		for _, case in cases do
			local self = Scripted.fake(root, case.states)
			local outcome = drive(self, root, observers)
			local frames = observation(outcome, "frames")
			expect({ frames.status, frames.detail }):toEqual { "failed", case.detail }
			expect(Scripted.at(self, "watch")):toBeNil()
			expect(Scripted.at(self, "read frames")):toBeNil()
			expect(observation(outcome, "clock").status):toBe "read"
		end
	end)

	it("fails an install when the first hold ended while a data model was not ready", function(_, context)
		local root = temporary(context, "verify-observers-slow-model")
		local observers: { Checkpoints.Observer } = {
			{ name = "ledger", context = "Server", install = "watch", read = "read" },
		}
		for _, states in { { held "entry", held "exit", DONE }, { held "entry", passed "entry", DONE } } do
			local self = Scripted.fake(root, states)
			local probes = 0
			self.respond = function(code: string): Lute.StudioExchange?
				if code ~= "return 'verify-observer-ready'" then
					return nil
				end
				probes += 1
				return if probes == 1 then { status = "answered", result = Scripted.failure "no Server" } else nil
			end
			local outcome = drive(self, root, observers)
			expect(observation(outcome, "ledger").status):toBe "failed"
			expect(observation(outcome, "ledger").detail):toBe "install: the hold at entry had ended"
			expect(outcome.checkpoints[#outcome.checkpoints].name):toBe "entry"
			expect(outcome.checkpoints[#outcome.checkpoints].image):toBeNil()
		end
	end)

	it("sees a hold that came and went between two polls", function(_, context)
		local root = temporary(context, "verify-observers-fast-hold")
		local observers: { Checkpoints.Observer } = { { name = "frames", install = "watch", read = "read frames" } }
		local missed = "its hold ended before the driver captured it"
		local second = '{"checkpoint":"exit","held":true,"holds":["entry","exit"]}'
		local both = '{"checkpoint":"exit","held":false,"holds":["entry","exit"]}'
		local cases: { { states: { string }, late: { [string]: string }, observed: string } } = {
			{ states = { second, DONE }, late = { entry = missed }, observed = "failed" },
			{ states = { both, DONE }, late = { entry = missed, exit = missed }, observed = "failed" },
			{ states = { '{"done":true,"holds":["entry"]}' }, late = { entry = missed }, observed = "failed" },
			{ states = { Scripted.IDLE, second, DONE }, late = { entry = missed }, observed = "read" },
		}
		for _, case in cases do
			local self = Scripted.fake(root, case.states)
			local outcome = drive(self, root, observers)
			local late: { [string]: string } = {}
			for _, row in outcome.checkpoints do
				if row.late then
					expect(row.image):toBeNil()
					late[row.name] = tostring(row.detail)
				end
			end
			expect(outcome.status):toBe "done"
			expect(late):toEqual(case.late)
			expect(observation(outcome, "frames").status):toBe(case.observed)
			expect(Scripted.at(self, "watch") ~= nil):toBe(case.observed == "read")
		end
		local broken = Scripted.fake(root, { '{"held":false,"holds":[1]}' })
		local outcome = drive(broken, root, observers)
		expect(outcome.status):toBe "timed_out"
		expect(tostring(outcome.detail)):toContain "unreadable poll"
	end)

	it("fails a read that returns nothing", function(_, context)
		local root = temporary(context, "verify-observers-empty")
		local self = Scripted.fake(root, { DONE })
		self.replies["read frames"] = ""
		self.replies.page = ""
		local outcome = drive(self, root, {
			{ name = "frames", read = "read frames" },
			{
				name = "trace",
				read = function(): string
					return "read frames"
				end,
			},
		})
		for _, record in outcome.observations do
			expect({ record.status, record.detail, record.text }):toEqual { "failed", "read: returned nothing" }
		end
	end)

	it("keeps reading after a page function raises, at a hold and at the end", function(_, context)
		local root = temporary(context, "verify-observers-raise")
		local function broken(): string
			error("no offset", 0)
		end
		local self = Scripted.fake(root, { held "entry", DONE })
		local outcome = drive(self, root, {
			{ name = "a", read = broken, at = "entry" },
			{ name = "b", read = "read b", at = "entry" },
			{ name = "c", read = broken },
			{ name = "d", read = "read d" },
		})
		expect(outcome.status):toBe "done"
		for _, name in { "a", "c" } do
			expect(observation(outcome, name).status):toBe "failed"
			expect(observation(outcome, name).detail):toBe "read raised: no offset"
		end
		for _, name in { "b", "d" } do
			expect(observation(outcome, name).status):toBe "read"
		end
		expect(Scripted.at(self, "release:entry") ~= nil):toBe(true)
	end)

	it("fails a text read that fills a whole page, because the rest may be cut off", function(_, context)
		local root = temporary(context, "verify-observers-cut")
		local self = Scripted.fake(root, { DONE })
		self.replies = { ["read long"] = "abcd", ["read short"] = "abc" }
		local outcome = drive(self, root, {
			{ name = "long", read = "read long" },
			{ name = "short", read = "read short" },
		}, function(options)
			options.pageBytes = 4
		end)
		expect(observation(outcome, "long").detail):toBe "read: 4 bytes may be cut off; give read as a function of offset and size"
		expect(observation(outcome, "short").text):toBe "abc"
	end)

	it("stops reading pages at the deadline of the drive", function(_, context)
		local root = temporary(context, "verify-observers-endless")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.respond = function(code: string): Lute.StudioExchange?
			if code ~= "endless" then
				return nil
			end
			self.clock.now += 10
			return { status = "answered", result = Scripted.text "abcd" }
		end
		local function endless(): string
			return "endless"
		end
		local outcome = drive(self, root, {
			{ name = "hold", read = endless, at = "entry" },
			{ name = "last", read = endless },
		}, function(options)
			options.pageBytes = 4
			options.deadlineSeconds = 60
		end)
		expect(observation(outcome, "hold").detail):toBe "read: more pages remained after 24 bytes at the deadline"
		expect(observation(outcome, "last").detail):toBe "read: more pages remained after 12 bytes at the deadline"
		expect(Scripted.at(self, "stop play") ~= nil):toBe(true)
	end)

	it("stops at once and names the cause wherever the session is lost", function(_, context)
		local root = temporary(context, "verify-observers-lost")
		local observers: { Checkpoints.Observer } = {
			{ name = "a", context = "Server", install = "watch a", read = "read a", at = "entry" },
			{ name = "b", context = "Server", install = "watch b", read = "read b", at = "entry" },
			{ name = "c", read = "read c" },
			{ name = "d", read = "read d" },
		}
		local lost = "studio_mcp_exited; the request may have been applied (possibly_sent)"
		local gone = "the session was lost"
		local cases = {
			{
				at = "poll",
				status = "faulted",
				detail = "poll: " .. lost,
				details = { gone, gone, gone, gone },
				never = "watch a",
			},
			{
				at = "release:entry",
				status = "faulted",
				detail = "release entry: " .. lost,
				details = { nil, nil, gone, gone },
				never = "read c",
			},
			{
				at = "return 'verify-observer-ready'",
				status = "faulted",
				detail = "Server readiness: " .. lost,
				details = { gone, gone, gone, gone },
				never = "watch a",
			},
			{
				at = "watch a",
				status = "faulted",
				detail = "observer a: install: " .. lost,
				details = { "install: " .. lost, gone, gone, gone },
				never = "watch b",
			},
			{
				at = "read a",
				status = "faulted",
				detail = "observer a: read: " .. lost,
				details = { "read: " .. lost, gone, gone, gone },
				never = "read b",
			},
			{
				at = "read c",
				status = "done",
				detail = nil,
				details = { nil, nil, "read: " .. lost, gone },
				never = "read d",
			},
		}
		for _, case in cases do
			local self = Scripted.fake(root, { held "entry", DONE })
			self.exchanges[case.at] = LOST
			local outcome = drive(self, root, observers)
			expect({ status = outcome.status, detail = outcome.detail }):toEqual {
				status = case.status,
				detail = case.detail,
			}
			for index, record in outcome.observations do
				expect(record.detail):toBe(case.details[index])
			end
			expect(Scripted.at(self, case.never)):toBeNil()
			expect(Scripted.at(self, "stop play") ~= nil):toBe(true)
		end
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
