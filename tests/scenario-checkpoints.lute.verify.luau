--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Core = require "../src/core"
local Lute = require "../src/lute"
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

local function clock(onWait: ((number) -> ())?): Scenario.Clock
	local now = 0
	return {
		now = function(): number
			return now
		end,
		sleep = function(seconds: number)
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
			clock = time,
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
		expect(events):toEqual { "hold:entry:nil", "release:entry:acknowledged" }
		expect(state.values[fields.STATE_ATTRIBUTE]):toBe "running"
		expect(state.values[fields.CHECKPOINT_ATTRIBUTE]):toBe "entry"
		expect(state.values[fields.LAST_CHECKPOINT_ATTRIBUTE]):toBe "entry"
		expect(emitter.holding()):toBe(nil)
		expect(emitter.released()):toEqual { { name = "entry", outcome = "acknowledged" } }
		expect(emitter.unacknowledged()):toEqual {}
		expect(state.writes[1]):toBe(fields.ACK_ATTRIBUTE .. "=nil")
	end)

	it("releases after its timeout and ignores an acknowledgment for another checkpoint", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local time = clock(function()
			state.values[fields.ACK_ATTRIBUTE] = "other"
		end)
		local emitter = Checkpoints.new { attributes = state.attributes, clock = time }
		expect(emitter.hold("exit", 1)):toBe "timed_out"
		expect(time.now()):toBeNear(1, 1e-9)
		expect(state.values[fields.STATE_ATTRIBUTE]):toBe "running"
		expect(state.values[fields.LAST_CHECKPOINT_ATTRIBUTE]):toBe "exit"
		expect(emitter.released()):toEqual { { name = "exit", outcome = "timed_out" } }
		expect(emitter.unacknowledged()):toEqual { "exit" }
	end)

	it("releases the hold when a wait raises and refuses repeated or invalid holds", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local emitter = Checkpoints.new {
			attributes = state.attributes,
			clock = {
				now = function(): number
					return 0
				end,
				sleep = function(_seconds: number): ()
					error("interrupted", 0)
				end,
			},
		}
		local ok, failure: unknown = pcall(emitter.hold, "entry", nil)
		expect(ok):toBe(false)
		expect(tostring(failure)):toBe "interrupted"
		expect(state.values[fields.STATE_ATTRIBUTE]):toBe "running"
		expect(emitter.holding()):toBe(nil)
		expect(emitter.released()):toEqual {}
		expect((pcall(emitter.hold, "entry", nil))):toBe(false)
		expect((pcall(emitter.hold, "", nil))):toBe(false)
		expect((pcall(emitter.hold, "next", 0))):toBe(false)
		expect((pcall(function()
			Checkpoints.new { attributes = state.attributes, clock = clock(nil), pollSeconds = 0 }
		end))):toBe(false)
	end)

	it("fails the hold when onHold raises, and publishes the reason instead of the held state", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local broken = true
		local emitter = Checkpoints.new {
			attributes = state.attributes,
			clock = clock(function()
				state.values[fields.ACK_ATTRIBUTE] = "exit"
			end),
			onHold = function()
				if broken then
					error("no camera", 0)
				end
			end,
		}
		local ok, reason: unknown = pcall(emitter.hold, "entry", nil)
		expect({ ok, reason }):toEqual { false, "no camera" }
		expect(table.find(state.writes, fields.STATE_ATTRIBUTE .. "=held")):toBeNil()
		expect(table.find(state.writes, fields.CHECKPOINT_ATTRIBUTE .. "=entry")):toBeNil()
		expect(state.values[assert(fields.FAILURE_ATTRIBUTE)]):toBe "the hold at entry failed: no camera"
		expect(emitter.released()):toEqual {}
		broken = false
		expect(emitter.hold "exit"):toBe "acknowledged"
	end)

	it("clears what an earlier run left on the same folder", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local failure = assert(fields.FAILURE_ATTRIBUTE)
		state.values[fields.CHECKPOINT_ATTRIBUTE] = "exit"
		state.values[fields.LAST_CHECKPOINT_ATTRIBUTE] = "exit"
		state.values[failure] = "the hold at exit failed: no camera"
		local holds = assert(fields.HOLD_ATTRIBUTE)
		state.values[holds .. 1], state.values[holds .. 2] = "entry", "exit"
		Checkpoints.new { attributes = state.attributes, clock = clock(nil) }
		expect({ state.values[holds .. 1], state.values[holds .. 2] }):toEqual {}
		expect({
			state.values[fields.CHECKPOINT_ATTRIBUTE],
			state.values[fields.LAST_CHECKPOINT_ATTRIBUTE],
			state.values[failure],
		}):toEqual {}
	end)

	it("stops pausing once closed, including a hold in progress", function()
		local state = store()
		local emitter: Scenario.CheckpointEmitter
		local time = clock(function()
			emitter.close()
		end)
		emitter = Checkpoints.new { attributes = state.attributes, clock = time }
		expect(emitter.hold "entry"):toBe "closed"
		expect(state.values[Checkpoints.FIELDS.STATE_ATTRIBUTE]):toBe "running"
		local writes = #state.writes
		expect(emitter.hold "exit"):toBe "closed"
		expect(#state.writes):toBe(writes)
		expect(emitter.released()):toEqual {
			{ name = "entry", outcome = "closed" },
			{ name = "exit", outcome = "closed" },
		}
		expect(emitter.unacknowledged()):toEqual { "entry", "exit" }
		expect((pcall(emitter.hold, "exit", nil))):toBe(false)
	end)

	it("stays usable when an attribute write raises while it starts a hold", function()
		local state = store()
		local failing = true
		local emitter = Checkpoints.new {
			attributes = {
				get = state.attributes.get,
				set = function(name: string, value: unknown)
					if failing and name == Checkpoints.FIELDS.CHECKPOINT_ATTRIBUTE then
						error("attribute refused", 0)
					end
					state.attributes.set(name, value)
				end,
			},
			clock = clock(function()
				state.values[Checkpoints.FIELDS.ACK_ATTRIBUTE] = "next"
			end),
		}
		local ok, reason: unknown = pcall(emitter.hold, "entry", nil)
		expect(ok):toBe(false)
		expect(tostring(reason)):toBe "attribute refused"
		expect(emitter.holding()):toBe(nil)
		expect(state.values[Checkpoints.FIELDS.STATE_ATTRIBUTE]):toBe "running"
		failing = false
		expect(emitter.hold "next"):toBe "acknowledged"
		expect(emitter.released()):toEqual { { name = "next", outcome = "acknowledged" } }
	end)

	it("stops the active clock while a checkpoint is held, whatever ends the hold", function()
		local state = store()
		local fields = Checkpoints.FIELDS
		local during: { number } = {}
		local emitter: Scenario.CheckpointEmitter
		local time = clock(function()
			if emitter.holding() == "entry" then
				table.insert(during, emitter.activeNow())
				if #during == 3 then
					state.values[fields.ACK_ATTRIBUTE] = "entry"
				end
			elseif emitter.holding() == "broken" then
				error("interrupted", 0)
			end
		end)
		emitter = Checkpoints.new {
			attributes = state.attributes,
			clock = time,
			pollSeconds = 0.5,
			onRelease = function()
				time.sleep(2)
			end,
		}
		time.sleep(4)
		expect(emitter.activeNow()):toBeNear(4, 1e-9)
		expect(emitter.hold "entry"):toBe "acknowledged"
		expect(during):toEqual { 4, 4, 4 }
		expect(time.now()):toBeNear(7.5, 1e-9)
		expect(emitter.activeNow()):toBeNear(4, 1e-9)
		time.sleep(1)
		expect(emitter.hold("exit", 1)):toBe "timed_out"
		expect(emitter.activeNow()):toBeNear(5, 1e-9)
		expect((pcall(emitter.hold, "broken", nil))):toBe(false)
		time.sleep(1)
		expect(emitter.activeNow()):toBeNear(6, 1e-9)
	end)

	it("counts a hold that starts in the release of another one only once", function()
		local state = store()
		local time = clock(nil)
		local emitter: Scenario.CheckpointEmitter
		emitter = Checkpoints.new {
			attributes = state.attributes,
			clock = time,
			timeoutSeconds = 2,
			onRelease = function(name: string)
				if name == "entry" then
					expect(emitter.hold "inner"):toBe "timed_out"
					expect(emitter.activeNow()):toBeNear(3, 1e-9)
				end
			end,
		}
		time.sleep(3)
		expect(emitter.hold "entry"):toBe "timed_out"
		expect(time.now()):toBeNear(7, 1e-9)
		expect(emitter.activeNow()):toBeNear(3, 1e-9)
		time.sleep(1)
		expect(emitter.activeNow()):toBeNear(4, 1e-9)
	end)

	it("writes only values when it uses the objects of an earlier run again", function()
		local built = Lute.chunk.load(
			[==[
local writes = {}
local function create(class)
	local values, children = {}, {}
	return setmetatable({}, {
		__index = function(_, key)
			if key == "FindFirstChild" then
				return function(_, name) return children[name] end
			elseif key == "IsA" then
				return function(_, wanted) return wanted == class end
			elseif key == "Add" then
				return function(child, name) children[name] = child end
			end
			return values[key]
		end,
		__newindex = function(self, key, value)
			table.insert(writes, key)
			values[key] = value
			if key == "Parent" then value.Add(self, values.Name) end
		end,
	})
end
local sink = readback.instances(create, create("Folder"))
readback.write(sink, names, "run-1", nil)
local first = table.clone(writes)
table.clear(writes)
readback.write(sink, names, "run-2", "[]")
return first, writes
]==],
			{
				environment = {
					names = NAMES,
					readback = Scenario.readback,
					setmetatable = setmetatable,
					table = table,
				},
			}
		)
		local first, second = built()
		local created = { "Name", "Parent" }
		for _ = 1, 3 do
			table.move({ "Value", "Name", "Parent" }, 1, 3, #created + 1, created)
		end
		expect(first):toEqual(created)
		expect(second):toEqual { "Value", "Value", "Value", "Value" }
	end)

	it("keeps one run folder for every write and refuses a name that another object uses", function(own)
		local engine = boot(own).engine
		local storage = engine.service "ReplicatedStorage"
		local sink = Scenario.readback.instances(engine.newInstance, storage)
		local folder = Scenario.readback.write(sink, NAMES, "run-1", nil)
		local function values(): { unknown }
			local found: { unknown } = {}
			for _, name in { NAMES.run, NAMES.results, NAMES.done } do
				local child = assert(folder:FindFirstChild(name))
				table.insert(found, { child.ClassName, child.Value })
			end
			return found
		end
		expect(values()):toEqual { { "StringValue", "run-1" }, { "StringValue", "" }, { "BoolValue", false } }
		expect(Scenario.readback.write(sink, NAMES, "run-2", "[]") == folder):toBe(true)
		expect(values()):toEqual { { "StringValue", "run-2" }, { "StringValue", "[]" }, { "BoolValue", true } }
		expect(#folder:GetChildren()):toBe(3)
		expect({ folder.Name, folder.ClassName, folder.Parent == storage }):toEqual { NAMES.folder, "Folder", true }
		folder.Name = "Elsewhere"
		local part = engine.newInstance "Part"
		part.Name, part.Parent = NAMES.folder, storage
		expect(function()
			Scenario.readback.write(sink, NAMES, "run-3", nil)
		end):toThrow("needs a Folder named " .. NAMES.folder .. ", but another object has that name")
	end)

	it("completes the handshake with the generated poll and release commands in a booted place", function(own)
		local view = boot(own)
		local engine = view.engine
		local sink = Scenario.readback.instances(engine.newInstance, engine.service "ReplicatedStorage")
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
		local preparing: { unknown } = {}
		local emitter = Checkpoints.new {
			attributes = Checkpoints.attributesOf(folder),
			clock = time,
			onHold = function(name: string)
				local state = Core.shape.record(Lute.parse(execute(commands.poll)), "poll")
				table.insert(preparing, { name = name, checkpoint = state.checkpoint, held = state.held })
			end,
		}
		expect(emitter.hold "entry"):toBe "acknowledged"
		expect(emitter.hold "exit"):toBe "acknowledged"
		expect(polls):toEqual { "entry", "exit" }
		expect(preparing):toEqual {
			{ name = "entry", held = false },
			{ name = "exit", checkpoint = "entry", held = false },
		}
		expect(Lute.parse(execute(commands.poll))):toEqual {
			checkpoint = "exit",
			holds = { "entry", "exit" },
			held = false,
			done = false,
		}
		expect(execute(commands.release "exit")):toBe "released|exit"
		expect((pcall(execute, commands.release "entry"))):toBe(false)
		local undriven = Checkpoints.new { attributes = Checkpoints.attributesOf(folder), clock = clock(nil) }
		expect(undriven.hold("missed", 1)):toBe "timed_out"
		expect(execute(commands.release "missed")):toBe "late|missed"
		expect(execute(commands.release "missed")):toBe "released|missed"
		expect((pcall(execute, Lute.scenario.sources(NAMES, "run-2", Checkpoints.FIELDS).release "exit"))):toBe(false)
		local faulty = Checkpoints.new {
			attributes = Checkpoints.attributesOf(folder),
			clock = clock(nil),
			onHold = function()
				error("no camera", 0)
			end,
		}
		expect((pcall(faulty.hold, "blocked", nil))):toBe(false)
		expect(Lute.parse(execute(commands.poll))):toEqual {
			failure = "the hold at blocked failed: no camera",
			holds = { "blocked" },
			held = false,
			done = false,
		}
		Scenario.readback.write(sink, NAMES, "run-1", '{"score":1}')
		Checkpoints.new { attributes = Checkpoints.attributesOf(folder), clock = clock(nil) }
		expect(Lute.parse(execute(commands.poll))):toEqual { holds = {}, held = false, done = true }
		folder:SetAttribute("last", "exit")
		folder:SetAttribute("state", "running")
		local custom = Lute.scenario.sources(NAMES, "run-1", {
			STATE_ATTRIBUTE = "state",
			HELD_STATE = "waiting",
			CHECKPOINT_ATTRIBUTE = "next",
			LAST_CHECKPOINT_ATTRIBUTE = "last",
			ACK_ATTRIBUTE = "ack",
			HOLD_ATTRIBUTE = "count",
		})
		expect(Lute.parse(execute(custom.poll))):toEqual { holds = { "exit" }, held = false, done = true }
		expect(execute(commands.result(1, 100))):toBe '{"score":1}'
	end)
end)

return nil
