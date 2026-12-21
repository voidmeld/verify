--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Core = require "../src/core"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Scenario = require "../src/scenario"
local boot = require "./booted-place"

local Checkpoints = Scenario.checkpoints
local NAMES = { folder = "ScenarioRun", run = "RunId", results = "Results", done = "Done" }

type Store = { values: { [string]: unknown }, attributes: Scenario.CheckpointAttributes, writes: { string } }

local function store(): Store
	local values: { [string]: unknown } = {}
	local writes: { string } = {}
	return {
		values = values,
		writes = writes,
		attributes = {
			get = function(name: string): unknown
				return values[name]
			end,
			set = function(name: string, value: unknown)
				values[name] = value
				table.insert(writes, name .. "=" .. tostring(value))
			end,
		},
	}
end

local function clock(onWait: ((number) -> ())?)
	local now = 0
	return {
		now = function(): number
			return now
		end,
		wait = function(seconds: number)
			now += seconds
			if onWait then
				onWait(now)
			end
		end,
	}
end

describe("scenario checkpoint emitter", function()
	it("holds until the acknowledgment names the checkpoint, then records it as passed", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local time = clock(function(now: number)
			if now >= 0.2 then
				state.values[fields.ACK_ATTRIBUTE] = "entry"
			end
		end)
		local events: { string } = {}
		local emitter = Checkpoints.new {
			attributes = state.attributes,
			now = time.now,
			wait = time.wait,
			pollSeconds = 0.1,
			onHold = function(name: string)
				table.insert(events, "hold:" .. name .. ":" .. tostring(state.values[fields.STATE_ATTRIBUTE]))
			end,
			onRelease = function(name: string, outcome: Scenario.CheckpointOutcome)
				table.insert(events, "release:" .. name .. ":" .. outcome)
			end,
		}
		state.values[fields.ACK_ATTRIBUTE] = "stale"
		expect(emitter.hold "entry"):toBe "acknowledged"
		expect(time.now()):toBeNear(0.2, 1e-9)
		expect(events):toEqual { "hold:entry:held", "release:entry:acknowledged" }
		expect(state.values[fields.STATE_ATTRIBUTE]):toBe "running"
		expect(state.values[fields.CHECKPOINT_ATTRIBUTE]):toBe "entry"
		expect(state.values[fields.LAST_CHECKPOINT_ATTRIBUTE]):toBe "entry"
		expect(emitter.holding()):toBe(nil)
		expect(emitter.passed()):toEqual { "entry" }
		expect(state.writes[1]):toBe(fields.ACK_ATTRIBUTE .. "=nil")
	end)

	it("releases after its timeout and ignores an acknowledgment for another checkpoint", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local time = clock(function()
			state.values[fields.ACK_ATTRIBUTE] = "other"
		end)
		local emitter = Checkpoints.new { attributes = state.attributes, now = time.now, wait = time.wait }
		expect(emitter.hold("exit", 1)):toBe "timed_out"
		expect(time.now()):toBeNear(1, 1e-9)
		expect(state.values[fields.STATE_ATTRIBUTE]):toBe "running"
		expect(state.values[fields.LAST_CHECKPOINT_ATTRIBUTE]):toBe "exit"
	end)

	it("releases the hold when a wait raises and refuses repeated or invalid holds", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local emitter = Checkpoints.new {
			attributes = state.attributes,
			now = function(): number
				return 0
			end,
			wait = function(_seconds: number): ()
				error("interrupted", 0)
			end,
		}
		local ok, failure: unknown = pcall(emitter.hold, "entry", nil)
		expect(ok):toBe(false)
		expect(tostring(failure)):toBe "interrupted"
		expect(state.values[fields.STATE_ATTRIBUTE]):toBe "running"
		expect(emitter.holding()):toBe(nil)
		expect((pcall(emitter.hold, "entry", nil))):toBe(false)
		expect((pcall(emitter.hold, "", nil))):toBe(false)
		expect((pcall(emitter.hold, "next", 0))):toBe(false)
		expect((pcall(function()
			Checkpoints.new { attributes = state.attributes, now = os.clock, wait = function() end, pollSeconds = 0 }
		end))):toBe(false)
	end)

	it("stops pausing once closed, including a hold in progress", function()
		local state = store()
		local emitter: Scenario.CheckpointEmitter
		local time = clock(function()
			emitter.close()
		end)
		emitter = Checkpoints.new { attributes = state.attributes, now = time.now, wait = time.wait }
		expect(emitter.hold "entry"):toBe "closed"
		expect(state.values[Checkpoints.FIELDS.STATE_ATTRIBUTE]):toBe "running"
		local writes = #state.writes
		expect(emitter.hold "exit"):toBe "closed"
		expect(#state.writes):toBe(writes)
		expect(emitter.passed()):toEqual { "entry" }
	end)

	it("completes the handshake with the generated poll and release commands in a booted place", function(own)
		local view = boot(own)
		local engine = view.engine
		local sink: Scenario.ReadbackSink<Roblox.Instance> = {
			createFolder = function(name: string): Roblox.Instance
				local storage = engine.service "ReplicatedStorage"
				local folder = storage:FindFirstChild(name) or engine.newInstance "Folder"
				folder.Name, folder.Parent = name, storage
				return folder
			end,
			writeString = function(folder: Roblox.Instance, name: string, value: string)
				local child = folder:FindFirstChild(name) or engine.newInstance "StringValue"
				child.Name, child.Value, child.Parent = name, value, folder
			end,
			writeBool = function(folder: Roblox.Instance, name: string, value: boolean)
				local child = folder:FindFirstChild(name) or engine.newInstance "BoolValue"
				child.Name, child.Value, child.Parent = name, value, folder
			end,
		}
		local folder = Scenario.readback.write(sink, NAMES, "run-1", nil)
		local commands = Lute.scenario.sources(NAMES, "run-1", Checkpoints.FIELDS)
		local function execute(source: string): string
			local reply = Lute.chunk.load(source, { environment = view.runtime.globals })()
			return tostring(reply)
		end
		local polls: { string } = {}
		local time = clock(function()
			local state = Core.shape.record(Lute.parse(execute(commands.poll)), "poll")
			local checkpoint = state.checkpoint
			table.insert(polls, tostring(checkpoint))
			if state.held == true and type(checkpoint) == "string" then
				expect(execute(commands.release(checkpoint))):toBe("released|" .. checkpoint)
			end
		end)
		local emitter = Checkpoints.new {
			attributes = Checkpoints.attributesOf(folder),
			now = time.now,
			wait = time.wait,
		}
		expect(emitter.hold "entry"):toBe "acknowledged"
		expect(emitter.hold "exit"):toBe "acknowledged"
		expect(polls):toEqual { "entry", "exit" }
		expect(Lute.parse(execute(commands.poll))):toEqual { checkpoint = "exit", held = false, done = false }
		expect(execute(commands.release "exit")):toBe "released|exit"
		expect((pcall(execute, commands.release "entry"))):toBe(false)
		expect((pcall(execute, Lute.scenario.sources(NAMES, "run-2", Checkpoints.FIELDS).release "exit"))):toBe(false)
		Scenario.readback.write(sink, NAMES, "run-1", '{"score":1}')
		expect(Lute.parse(execute(commands.poll))):toEqual { checkpoint = "exit", held = false, done = true }
		expect(execute(commands.result(1, 100))):toBe '{"score":1}'
	end)
end)

return nil
