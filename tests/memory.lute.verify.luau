--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local F = require "./lib/checks-fixture"
local noop, val, eq = F.noop, F.val, F.eq
local Memory = require "../src/lute/memory"
local M = (require "../src/lute").memory
local Scheduler = require "../src/roblox/scheduler"
local Datatypes = require "../src/roblox/datatypes"
local Environment = require "../src/roblox/environment"

local MB = 1024 * 1024
local function weak(token: {}?): Memory.Witness
	local w: { token: {}? } = { token = token }
	return setmetatable(w, { __mode = "" })
end
local function fake(heap: () -> number, onWitness: (() -> ())?, grow: (() -> { string })?): Memory.Memory
	local now = 0
	local function tick()
		now += 1
		return now
	end
	local function wit()
		if onWitness then
			onWitness()
		end
		return weak(nil)
	end
	return M.create { now = tick, heap = heap, witness = wit, growStringTable = grow, pressure = noop }
end
local function mrun<S>(
	mem: Memory.Memory,
	setup: () -> S,
	body: (S) -> (),
	td: ((S) -> ())?,
	cyc: number?,
	reh: number?,
	warm: number?,
	iters: number?
): Memory.Result
	local spec: Memory.Spec<S> = {
		setup = setup,
		run = body,
		teardown = td or noop,
		iterations = iters or 1,
		rehearsals = reh,
		warmup = warm,
	}
	return mem.measure(spec, if cyc then { cycles = cyc } else nil)
end
local function bufRun(mb: number, byte: number, cyc: number?, warm: number?, iters: number?): Memory.Result
	local function setup()
		return buffer.create(mb * MB)
	end
	local function run(s: buffer)
		buffer.writeu8(s, 0, byte)
	end
	local function td(s: buffer)
		eq(buffer.readu8(s, 0), byte)
	end
	return mrun(M, setup, run, td, cyc, nil, warm, iters)
end
local function log(list: { string }, tag: string): (...unknown) -> ()
	return function()
		table.insert(list, tag)
	end
end

describe("retained heap estimates", function()
	it("resolves smaller retained allocations without retaining collection pressure", function()
		local r = bufRun(1, 17, 8)
		expect(r.mountedKb > 960 and r.mountedKb < 1088):toBeTrueWith(
			`mounted {r.mountedKb} teardown {r.teardownRetainedKb} baseline {r.baseline.heapKb}`
		)
		eq(r.teardownRetainedKb < 32, true)
	end)
	it("finds a retained buffer and observes its release after the state scope ends", function()
		local r = bufRun(4, 42, nil, 2, 3)
		local ok = r.mountedKb > 3968 and r.mountedKb < 4224
		eq({ r.method, ok, r.teardownRetainedKb < 128, r.mounted.cycles }, { M.METHOD, true, true, 4 })
	end)
	it("retains evidence of an allocation deliberately held beyond teardown", function(own)
		local held: { buffer } = {}
		own(function()
			table.clear(held)
		end)
		local r = mrun(
			M,
			function()
				return buffer.create(4 * MB)
			end,
			noop,
			function(s: buffer)
				table.insert(held, s)
			end
		)
		expect(r.mountedKb > 3968):toBeTrueWith(`mounted {r.mountedKb}`)
		expect(r.releasedKb < 128):toBeTrueWith(`released {r.releasedKb}`)
		eq({ r.teardownRetainedKb > 3968, #held }, { true, 1 })
	end)
	it("bounds collection progress by allocations and time", function()
		local clock = 0
		local mem = M.create {
			now = function()
				return clock
			end,
			heap = val(100),
			witness = function()
				return weak {}
			end,
			pressure = function()
				clock += 1
			end,
		}
		expect(function()
			mem.settle { maxAllocations = 2, deadlineSeconds = 100 }
		end):toThrow "allocation limit"
		expect(function()
			mem.settle { maxAllocations = 100, deadlineSeconds = 2 }
		end):toThrow "deadline"
	end)
	it("rejects invalid collection bounds and heap readings", function()
		for _, c in { 0, 1, 2.5, math.huge, math.nan } do
			expect(function()
				M.settle { cycles = c }
			end):toThrow "cycles"
		end
		expect(function()
			fake(val(math.nan)).settle()
		end):toThrow "heap reading"
	end)
	it("runs cleanup after a workload error and keeps both failures", function()
		local cleaned = false
		expect(function()
			mrun(M, val(1), function()
				error("workload failed", 0)
			end, function()
				cleaned = true
				error("release failed", 0)
			end)
		end):toThrow "workload failed; cleanup failed: release failed"
		eq(cleaned, true)
	end)
end)

describe("rehearsed lifecycles", function()
	it("keeps a one-time cache out of teardown retention after a rehearsal", function()
		local function measured(reh: number): number
			local cache: { buffer } = {}
			return mrun(M, val(true), function()
				if #cache == 0 then
					table.insert(cache, buffer.create(2 * MB))
				end
			end, nil, 4, reh).teardownRetainedKb
		end
		local cold, reh = measured(0), measured(1)
		expect(cold > 1900):toBeTrueWith(`cold teardown {cold}`)
		expect(reh < 256):toBeTrueWith(`rehearsed teardown {reh}`)
	end)
	it("still finds growth that repeats every lifecycle", function()
		local held: { buffer } = {}
		local r = mrun(M, val(true), function()
			table.insert(held, buffer.create(MB))
		end, nil, 4, 1)
		expect(r.teardownRetainedKb > 960):toBeTrueWith(`teardown {r.teardownRetainedKb}`)
		eq(#held, 2)
	end)
	it("settles a rehearsal the same way as the measured lifecycle", function()
		local steps: { string } = {}
		local function setup()
			table.insert(steps, "setup")
			return true
		end
		mrun(fake(val(1), log(steps, "settle")), setup, noop, log(steps, "teardown"), 2, 1)
		eq(
			table.concat(steps, " "),
			"setup settle settle teardown settle settle setup settle settle teardown settle settle"
		)
	end)
	it("grows the string table before anything it would otherwise count as retained", function()
		local steps: { string } = {}
		local function grow()
			table.insert(steps, "grow")
			return { "anchor" }
		end
		local function setup()
			table.insert(steps, "setup")
			return true
		end
		mrun(fake(val(1), log(steps, "settle"), grow), setup, noop, nil, 2, 1)
		eq(table.concat(steps, " ", 1, 4), "grow settle settle setup")
	end)
	it("does not count string table capacity reached during a lifecycle as retained", function()
		local held: { string } = {}
		local r = mrun(M, function()
			held = table.create(70000, "")
			return true
		end, function()
			for i = 1, 70000 do
				held[i] = `retained{i}`
			end
		end, function()
			held = {}
		end, 4, 1)
		expect(r.teardownRetainedKb < 256):toBeTrueWith(`teardown {r.teardownRetainedKb}`)
	end)
	it("measures the mounted footprint from the baseline and the release from the teardown", function()
		local heap = 100
		local r = mrun(
			fake(function()
				return heap
			end),
			function()
				heap = 150
				return true
			end,
			noop,
			function()
				heap = 90
			end,
			2
		)
		eq({ r.mountedKb, r.releasedKb, r.teardownRetainedKb }, { 50, 60, 0 })
	end)
	it("rejects a negative rehearsal count", function()
		expect(function()
			mrun(M, val(true), noop, nil, nil, -1)
		end):toThrow "memory rehearsals must be a nonnegative integer"
	end)
end)

describe("engine scheduler retention", function()
	it("releases terminal task contexts while callers retain their threads", function()
		for _, terminal in { "finished", "failed", "cancelled" } do
			local s, probe: { context: {}? } = Scheduler.create(), {}
			setmetatable(probe, { __mode = "v" })
			local thread = (function(): thread
				local ctx = {}
				probe.context = ctx
				return s.spawnTagged(ctx, function()
					if terminal == "failed" then
						error("task failed", 0)
					elseif terminal == "cancelled" then
						s.wait(1)
					end
				end)
			end)()
			if terminal == "cancelled" then
				s.cancel(thread)
			end
			M.settle { cycles = 4 }
			eq({ probe.context, coroutine.status(thread), s.pending() }, { nil, "dead", 0 })
		end
	end)
	it("preserves a suspended task's context until it completes", function()
		local s, ctx, seen: { unknown } = Scheduler.create(), {}, {}
		local thread = s.spawnTagged(ctx, function()
			table.insert(seen, s.context())
			s.wait(1)
			table.insert(seen, s.context())
		end)
		M.settle { cycles = 4 }
		s.advance(1)
		s.drain(16)
		eq({ seen, coroutine.status(thread) }, { { ctx, ctx }, "dead" })
	end)
	it("releases a finished tagged thread", function()
		local s, probe: { [thread]: true } = Scheduler.create(), {}
		setmetatable(probe, { __mode = "k" });
		(function()
			probe[s.spawnTagged("finished", noop)] = true
		end)()
		s.drain(16)
		for _ = 1, 512 do
			if next(probe) == nil then
				break
			end
			buffer.create(64 * 1024)
		end
		eq(next(probe), nil)
	end)
end)

describe("engine registry capacity", function()
	it("releases datatype registry capacity after a burst", function()
		local r = mrun(M, function()
			local v: { Datatypes.UDim2Value } = {}
			for i = 1, 32768 do
				v[i] = Datatypes.UDim2.new(0, i, 0, i)
			end
			return v
		end, function(v: { Datatypes.UDim2Value })
			F.be(v[32768].X.Offset, 32768)
		end, nil, 8)
		expect(r.mountedKb > 2048):toBeTrueWith(`mounted {r.mountedKb}`)
		expect(r.teardownRetainedKb < 128):toBeTrueWith(`teardown {r.teardownRetainedKb}`)
	end)
	it("releases instance registration capacity after an environment is discarded", function()
		type State = { env: Environment.Environment, objects: { Environment.Instance } }
		local r = mrun(M, function(): State
			local env, objects: { Environment.Instance } = Environment.create(), {}
			for i = 1, 32768 do
				objects[i] = env.createInstance "Folder"
			end
			return { env = env, objects = objects }
		end, function(s: State)
			F.be(s.env.liveObjects(), 32768)
		end, function(s: State)
			for _, o in s.objects do
				o:Destroy()
			end
		end, 8)
		expect(r.teardownRetainedKb < 128):toBeTrueWith(`teardown {r.teardownRetainedKb}`)
	end)
	it("collects discarded environments and keeps the type names of a live one", function()
		local live, probe: { unknown } = Environment.create(), {}
		(function()
			for _ = 1, 8 do
				local env = Environment.create()
				table.insert(probe, env)
				table.insert(probe, getmetatable(env.root))
			end
		end)()
		eq(#probe, 16)
		setmetatable(probe, { __mode = "v" })
		M.settle { cycles = 4 }
		eq(next(probe), nil)
		local folder, object = live.root, live.createEngineObject "Object"
		eq({ Environment.typeName(folder), Environment.typeName(object) }, { "Instance", "Object" })
		eq({ Environment.isInstance(folder), Environment.isInstance(object) }, { true, false })
		eq({ folder:IsA "Instance", object:IsA "Object", object:IsA "Instance" }, { true, true, false })
	end)
	it("releases a child that takes an indexed parent below the index threshold", function()
		local env, probe: { child: Environment.Instance? } = Environment.create(), {}
		local parent = env.createInstance("Folder", { Parent = env.root })
		for i = 1, 16 do
			env.createInstance("Folder", { Name = `c{i}`, Parent = parent })
		end
		setmetatable(probe, { __mode = "v" });
		(function()
			for _ = 1, 3 do
				probe.child = parent:FindFirstChild "c16"
			end
			assert(probe.child):Destroy()
		end)()
		M.settle { cycles = 4 }
		eq({ probe.child, #parent:GetChildren(), parent:FindFirstChild "c16" }, { nil, 15, nil })
	end)
	it("releases the signals of destroyed instances while their environment stays alive", function()
		local env = Environment.create()
		local function cycle()
			for _ = 1, 2000 do
				local o = env.createInstance "Folder"
				o:GetPropertyChangedSignal("Name"):Connect(noop)
				o.Changed:Connect(noop)
				o.AncestryChanged:Connect(noop)
				o:Destroy()
			end
		end
		cycle()
		local before = M.settle({ cycles = 8 }).heapKb
		cycle()
		cycle()
		local after = M.settle({ cycles = 8 }).heapKb
		expect(after - before < 64):toBeTrueWith(`retained {after - before} KiB`)
	end)
	it("returns registry capacity after a burst of instances while their environment stays alive", function()
		local env, before = Environment.create(), M.settle({ cycles = 8 }).heapKb
		local function burst()
			local objects: { Environment.Instance }, root = {}, env.createInstance "Frame"
			for i = 1, 32768 do
				local o = env.createInstance "Frame"
				o.Parent, objects[i] = root, o
			end
			for _, o in objects do
				o:Destroy()
			end
			table.clear(objects)
			root:Destroy()
		end
		burst()
		local after = M.settle({ cycles = 8 }).heapKb
		expect(after - before < 128):toBeTrueWith(`retained {after - before} KiB`)
	end)
	it("reads the same mounted heap whatever the number of strings already alive", function()
		local readings: { number } = {}
		for offset = 0, 280000, 40000 do
			local alive = table.create(offset, "")
			for i = 1, offset do
				alive[i] = `alive{i}`
			end
			local r = mrun(M, function(): { string }
				return {}
			end, function(s)
				for i = 1, 40000 do
					s[i] = `mounted{i}`
				end
			end, table.clear, 8)
			table.insert(readings, r.mountedKb)
			F.be(#alive, offset)
		end
		local low, high = math.min(table.unpack(readings)), math.max(table.unpack(readings))
		expect(high - low < 256):toBeTrueWith(`mounted readings {table.concat(readings, ", ")} KiB`)
	end)
end)
return nil
