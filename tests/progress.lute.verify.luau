--!strict

local Test = require "./harness"
local Answering = require "./lib/answering-host"
local manualClock = require "./lib/manual-clock"
local throws = require("./brief").throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local temporary = require "./temporary"

local fs = require "@std/fs"
local Core = require "../src/core"
local Experience = require "../src/core/operations"
local Files = require "../src/lute/files"
local Platform = require "../src/lute/platform"
local ProgressFile = require "../src/lute/progress-file"
local Roblox = require "../src/roblox"
local StudioProgress = require "../src/lute/studio-progress"
local StudioEngine = require "./studio-engine"
local Wire = require "../src/lute/wire"

local function simulator(output: string): Platform.Options
	return {
		host = "simulator",
		entry = "examples/platform-entry.luau",
		caseIds = { "instance-state" },
		output = output,
		deadlineSeconds = 300,
	}
end

local function historyReader(rows: { unknown }): StudioEngine.Engine
	return StudioEngine.new {
		game = {
			GetService = function(_self: unknown, name: string): unknown
				return if name == "LogService"
					then {
						GetLogHistory = function()
							return rows
						end,
					}
					else {
						JSONEncode = function(_http: unknown, value: unknown): string
							return Wire.encode(value)
						end,
					}
			end,
		},
	}
end

local ask, Channel = Answering.ask, Roblox.progressChannel
local LOGGER = Channel.LOGGER
local clock = manualClock()

local function now(): number
	return clock.now()
end

local function options(events: { Core.ProgressEvent }, silent: string?): Core.RunOptions
	clock = manualClock()
	return {
		executor = "progress-test",
		capabilities = { "query:answer" },
		progress = Core.progress.create("run-1", function(event: Core.ProgressEvent)
			table.insert(events, event)
		end),
		bind = function(): Experience.Host
			return Answering.host(clock, if silent ~= nil then { [silent] = true } else {})
		end,
	}
end

local function collecting(rows: { unknown }): (string, unknown) -> ()
	return function(_message: string, context: unknown)
		table.insert(rows, { loggerFullPath = LOGGER, context = context })
	end
end

local function twoActorCase(): Core.NamedCase
	return {
		id = "two-actors",
		name = "two actors",
		requires = { "query:answer" },
		timeoutSeconds = 600,
		run = function(context: Core.Context)
			context:perform("server", ask, nil)
			context:perform("client-1", ask, nil)
			context:perform("client-2", ask, nil, 2)
		end,
	}
end

describe("run progress", function()
	it("refuses executable event records before reading their fields", function()
		local invoked = false
		local function reject()
			invoked = true
			error "progress metamethod must not run"
		end
		local event = setmetatable({}, { __index = reject, __iter = reject })
		expect((pcall(Core.progress.valid, event, "run-1"))):toBe(false)
		expect(invoked):toBe(false)
	end)

	it("orders per-actor events with one monotonic sequence and never changes the report", function()
		local events: { Core.ProgressEvent } = {}

		local report = Core.runCases({ twoActorCase() }, options(events, nil), now)
		local plain = Core.runCases({ twoActorCase() }, options({}, nil), now)
		expect(report.passed):toBe(1)
		expect(#events):toBe(6)
		for index, event in events do
			expect(event.sequence):toBe(index)
			expect(event.runId):toBe "run-1"
			expect(event.caseId):toBe "two-actors"
		end
		expect(events[1].actor):toBe "server"
		expect(events[1].phase):toBe "started"
		expect(events[2].phase):toBe "finished"
		expect(events[2].status):toBe "passed"
		expect(events[3].actor):toBe "client-1"
		expect(events[5].actor):toBe "client-2"
		expect(events[5].step):toBe "query answer"
		expect(#Core.progress.pending(events)):toBe(0)
		local stripped = Core.decode(report)
		expect(stripped.passed):toBe(plain.passed)
		expect(#stripped.results[1].steps):toBe(#plain.results[1].steps)
	end)

	it("leaves a started step open until it finishes so a watchdog can see a stalled actor", function()
		local events: { Core.ProgressEvent } = {}
		local report = Core.runCases({ twoActorCase() }, options(events, "client-2"), now)
		expect(report.timedOut):toBe(1)
		expect(events[#events].phase):toBe "finished"
		expect(events[#events].status):toBe "timed_out"
		expect(#Core.progress.pending(events)):toBe(0)
		local cut = table.move(events, 1, #events - 1, 1, {})
		local open = Core.progress.pending(cut)
		expect(#open):toBe(1)
		expect(open[1].actor):toBe "client-2"
		expect(open[1].step):toBe "query answer"
	end)

	it("a failing listener does not change the run", function()
		local calls = 0
		local report = Core.runCases({ twoActorCase() }, {
			executor = "progress-test",
			capabilities = { "query:answer" },
			progress = Core.progress.create("run-1", function()
				calls += 1
				error "listener failed"
			end),
			bind = options({}, nil).bind,
		}, now)
		expect(report.passed):toBe(1)
		expect(calls > 0):toBe(true)
	end)

	it("collects structured contexts in order, deduplicates and rejects invalid events", function()
		local rows: { unknown } = {}
		local publisher = Channel.publisher("/tmp/run/1", "abc123", function(message, context)
			table.insert(rows, { message = message, loggerFullPath = LOGGER, context = context })
		end)
		publisher.publish("dir/case::one", "client/1", "step/one", "started", nil)
		publisher.publish("dir/case::one", "client/1", "step/one", "finished", "passed")
		table.insert(rows, rows[1])
		table.insert(rows, { loggerFullPath = "Other", context = {} })
		local collected = Channel.collect(rows, "abc123", "/tmp/run/1")
		expect(#collected.events):toBe(2)
		expect(collected.events[1].sequence):toBe(1)
		expect(collected.events[2].sequence):toBe(2)
		expect(collected.events[1].caseId):toBe "dir/case::one"
		expect(collected.rejected):toBe(0)
		local foreign = Channel.collect(rows, "different", "/tmp/run/1")
		expect(foreign.foreign):toBe(3)
		expect(#foreign.events):toBe(0)
		table.insert(rows, { loggerFullPath = LOGGER })
		table.insert(rows, { loggerFullPath = LOGGER, context = { token = "abc123", event = {} } })
		local broken = Channel.collect(rows, "abc123", "/tmp/run/1")
		expect(broken.rejected):toBe(2)
		expect(#broken.events):toBe(2)
		expect(broken.first):toContain "context"
	end)
end)

describe("Studio progress history", function()
	it("pages only newer events of the token and retains malformed contexts for diagnosis", function()
		local rows: { unknown } = {}
		local token = 'quoted"\\é'
		local receive = collecting(rows)
		local own = Channel.publisher("run", token, receive)
		local foreign = Channel.publisher("other", "foreign", receive)
		own.publish("case", "client", "step", "started", nil)
		foreign.publish("case", "client", "step", "started", nil)
		own.publish("case", "client", "step", "finished", "passed")
		table.insert(rows, { loggerFullPath = LOGGER })
		table.insert(rows, { loggerFullPath = LOGGER, context = { token = token, event = {} } })
		local native = historyReader(rows)
		local page = native.run("Client", Channel.readPage(token, 1))
		local collected = Channel.collect(Wire.array(Wire.parse(page)), token, "run")
		expect(#page <= 32768):toBe(true)
		expect(#collected.events):toBe(1)
		expect(collected.events[1].sequence):toBe(2)
		expect(collected.rejected):toBe(2)
		expect(collected.foreign):toBe(0)
		local all = Channel.collect(Wire.array(Wire.parse(native.run("Client", Channel.read))), token, "run")
		expect(#all.events):toBe(2)
		expect(all.foreign):toBe(1)
	end)

	it("refuses an oversized event and invalid cursors instead of truncating progress", function()
		local rows: { unknown } = {}
		local publisher = Channel.publisher("run", "token", collecting(rows))
		publisher.publish("case", "client", string.rep("x", 40000), "started", nil)
		local native = historyReader(rows)
		throws("page limit", native.run, "Client", Channel.readPage("token", 0))
		for _, cursor in { -1, 1.5, math.huge, math.nan } do
			throws("cursor", Channel.readPage, "token", cursor)
		end
		throws("token", Channel.readPage, "", 0)
	end)

	it("reports overwritten history while appending each surviving sequence once", function(_, caseContext)
		local root = temporary(caseContext, "verify-progress-history")
		local path = root .. "/events.jsonl"
		local rows: { unknown } = {}
		local listener = StudioProgress.listener(path, "run", function()
			return Wire.encode(rows)
		end)
		local publisher = Channel.publisher("run", listener.token, collecting(rows))
		publisher.publish("case", "server", "step", "started", nil)
		publisher.publish("case", "server", "step", "finished", "passed")
		table.remove(rows, 1)
		listener.poll()
		listener.finish()
		local events = ProgressFile.read(path, "run")
		expect(#events):toBe(1)
		expect(events[1].sequence):toBe(2)
		expect(fs.readFileToString(path .. ".diagnostics")):toContain "history lost"
	end)
end)
describe("platform progress", function()
	it("a simulator run appends progress lines and replays them to the listener without changing the report", {
		timeoutSeconds = 600,
		run = function(_, caseContext)
			local root = temporary(caseContext, "verify-progress-tests")
			local heard: { Core.ProgressEvent } = {}
			local settings = simulator(root)
			settings.progressFile = root .. "/steps.jsonl"
			settings.onProgress = function(event)
				table.insert(heard, event)
			end
			local result = Platform.run(settings)
			expect(result.report.passed):toEqual(1)
			local written = ProgressFile.read(root .. "/steps.jsonl", result.directory)
			expect(#written > 0):toBe(true)
			expect(#heard):toBe(#written)
			for index, event in heard do
				expect(event.sequence):toBe(index)
				expect(event.caseId):toBe "instance-state"
			end
			local plain = Platform.run(simulator(root .. "/plain"))
			expect(plain.report.passed):toBe(1)
			expect(fs.exists(root .. "/plain/progress.jsonl")):toBe(false)
		end,
	})
	it("refuses progress on a host that cannot report it", function()
		local result = Platform.run {
			host = "player",
			entry = "examples/platform-entry.luau",
			placeId = 1,
			output = Files.temporary "verify-progress-refused",
			progressFile = Files.temporary "verify-progress-refused" .. "/p.jsonl",
		}
		expect(result.report.failed):toBe(1)
		fs.removeDirectory(Files.temporary "verify-progress-refused", { recursive = true })
	end)
end)

return nil
