--!strict

local Test = require "./harness"
local F = require "./lib/place-fixture"
local R = require "../src/roblox"
local D = require "../src/roblox/datatypes"
local E = require "../src/roblox/environment"
local describe, it, expect = Test.describe, Test.it, Test.expect
local noop, const, inv, sig, push = F.noop, F.const, F.invoke, F.sig, F.push
local rd, wr, throws, clean, we, ok = F.read, F.write, F.throws, F.clean, F.widgetEnv, F.ok
local counter, flag, collect, raise = F.counter, F.flag, F.collect, F.raise
type Inst = E.Instance

describe("roblox test environment", function()
	it("class defaults require declared properties and allocate no instances", function()
		local e = we()
		local n, dp = e.liveObjects(), e.defaultClassProperty
		assert(dp("Widget", "Count") == 0 and dp("Widget", "Archivable") == true and e.liveObjects() == n)
		assert(not ok(dp, "Missing", "Count") and not ok(dp, "Widget", "Missing"))
	end)

	it("checked instance lookup preserves identity and rejects unregistered values", function()
		local e, mk = we()
		local w = mk "Widget"
		local v: unknown = w
		assert(rawget(w, "__state") == nil and select("#", R.assertInstance(v)) == 1)
		local inst = R.assertInstance(v)
		e.poke(inst, "Count", 7)
		assert(inst == w and w.Count == 7)
		w:Destroy()
		expect(R.assertInstance(v)):toBe(w)
		local bads: { unknown } = { false, 1, "Instance", {}, { ClassName = "Widget" }, D.Vector2.zero }
		for _, bad in bads do
			throws("expected a simulated Instance", R.assertInstance, bad)
		end
		throws("expected a simulated Instance", R.assertInstance, nil)
	end)

	it("native signal and connection type identity belongs only to authoritative signals", function()
		local e, mk = we()
		local tn, s, w = E.typeName, e.newSignal(), mk "Widget"
		local c = s:Connect(noop)
		expect({ tn(s), tn(c), tn(e.heartbeat), tn(w.Pinged) }):toEqual {
			"RBXScriptSignal",
			"RBXScriptConnection",
			"RBXScriptSignal",
			"RBXScriptSignal",
		}
		for _, fake in
			{
				{ Connect = noop, Wait = noop },
				{ Connect = s.Connect, Wait = s.Wait },
				{ Connected = true, Disconnect = c.Disconnect },
			}
		do
			expect(tn(fake)):toBe "table"
		end
		c:Disconnect()
		w:Destroy()
		assert(tn(c) == "RBXScriptConnection" and e.liveConnections() == 0 and tn(w) == "Instance" and E.isInstance(w))
	end)

	it("reads stored and authored values and counts listeners without creating a signal", function()
		local e =
			E.create { classes = { Lamp = { super = "Instance", properties = { Power = 1 }, events = { "Lit" } } } }
		local lamp = e.createInstance "Lamp"
		local before, plain = { e.authoredOf(lamp, "Power") }, e.listenersOf(lamp, "Lit")
		lamp.Power = 2
		local after = { e.authoredOf(lamp, "Power") }
		assert(before[1] == 1 and before[2] == false and after[1] == 2 and after[2] == true and plain == 0)
		e.signalOf(lamp, "Lit")
		e.event(lamp, "Lit"):Connect(noop)
		assert(e.listenersOf(lamp, "Lit") == 1)
		throws("not a valid member", e.authoredOf, lamp, "Missing")
		throws("not a valid member", e.listenersOf, lamp, "Missing")
		e.withhold(lamp, "Power", "unsupported_test")
		assert(e.storedOf(lamp, "Power") == nil)
		throws("unsupported_test", e.propertyOf, lamp, "Power")
	end)

	it("Studio 0.744 Objects inherit only Object members and use environment-owned cleanup", function()
		local e = E.create { classes = { VirtualInput = { super = "Object", creatable = false } } }
		local o = e.createEngineObject "VirtualInput"
		assert(o.ClassName == "VirtualInput" and o:IsA "VirtualInput" and o:IsA "Object" and not o:IsA "Instance")
		assert(not E.isInstance(o) and E.typeName(o) == "Object")
		throws("expected a simulated Instance", R.assertInstance, o)
		for _, m in { "Name", "Archivable", "Parent", "Destroy", "GetChildren", "ChildAdded", "Destroying" } do
			throws("not a valid member", rd, o, m)
		end
		throws("not a valid member", wr, o, "Parent", e.root)
		throws("Unable to create", e.createInstance, "VirtualInput", nil)
		throws("requires an Instance class", e.createEngineInstance, "VirtualInput", nil)
		throws("Unable to create", e.createEngineObject, "Missing", nil)
		local ch = o.Changed:Connect(noop)
		assert(o:GetPropertyChangedSignal "ClassName" == o:GetPropertyChangedSignal "ClassName")
		assert(e.liveConnections() == 1 and e.liveObjects() == 1)
		throws("must belong to this environment", E.create().releaseObject, o)
		e.releaseObject(o)
		e.releaseObject(o)
		assert(E.typeName(o) == "Object" and not E.isInstance(o) and not ch.Connected)
		assert(e.liveConnections() == 0 and e.liveObjects() == 0)
	end)

	it(
		"scoped method doubles restore predecessors, preserve explicit assignments and keep computed precedence",
		function()
			local e, _, fl = we()
			local o = fl()
			local b, f, s = e.fakeOn(o, "Read", const(1)), e.fakeOn(o, "Read", const(2)), e.fakeOn(o, "Read", const(3))
			local function read(): unknown
				return (inv(o.Read, o))
			end
			assert(o.Read == o.Read and read() == 3)
			f()
			assert(read() == 3)
			s()
			assert(read() == 1)
			s()
			f()
			assert(read() == 1)
			b()
			expect(ok(read)):toBe(false)
			local de = E.create { functionDoubles = true }
			local dObj = de.createInstance "Folder"
			dObj.Read = const(7)
			local d = de.fakeOn(dObj, "Read", const(9))
			dObj.Read = const(11)
			d()
			expect(inv(dObj.Read, dObj)):toEqual(11)
			local comp: { [string]: E.Computed } = {}
			local ce = E.create { computed = comp }
			local fo = ce.createInstance "Folder"
			fo:SetAttribute("Value", 7)
			local m = fo.GetAttribute
			assert(type(m) == "function" and m(fo, "Value") == 7)
			local rel = ce.fakeOn(fo, "GetAttribute", const(11))
			assert(type(fo.GetAttribute) == "function" and inv(fo.GetAttribute, fo, "Value") == 11)
			rel()
			expect(fo.GetAttribute):toBe(m)
			comp["Folder.GetAttribute"] = const(13)
			expect(fo.GetAttribute):toEqual(13)
			comp["Folder.GetAttribute"] = nil
			assert(fo.GetAttribute == m and m(fo, "Value") == 7)
		end
	)

	it("yielding signal listeners do not suspend the emitter or other listeners", function()
		local e = we()
		local s: E.Signal<number>, w: thread?, done, seen = e.newSignal(), nil, 0, 0
		s:Connect(function(v: number)
			e.scheduler.block(function(t: thread)
				w = t
			end)
			done = v
		end)
		s:Connect(function(v: number)
			seen = v
		end)
		s:Fire(7)
		assert(seen == 7 and done == 0)
		s:DisconnectAll()
		e.scheduler.resume(assert(w))
		e.scheduler.drain(20)
		assert(done == 7 and #e.scheduler.failures == 0)
	end)

	it("Signal.Wait delivers tuples with nils, releases on cancel and preserves scheduler contexts", function()
		local e = we()
		local s: E.Signal, res: { [number]: unknown, n: number }? = e.newSignal(), nil
		s:Fire "past"
		local wt = e.task.spawn(function()
			res = table.pack(s:Wait())
		end)
		e.scheduler.drain(20)
		assert(res == nil and e.liveConnections() == 1)
		s:Fire("next", nil, 3, nil)
		s:Fire "later"
		expect(e.liveConnections()):toEqual(0)
		e.scheduler.drain(20)
		local v = assert(res)
		assert(v.n == 4 and v[1] == "next" and v[2] == nil and v[3] == 3 and v[4] == nil)
		assert(coroutine.status(wt) == "dead" and #e.scheduler.failures == 0)
		local hit, got = flag()
		local c = e.task.spawn(function()
			s:Wait()
			hit()
		end)
		e.scheduler.drain(20)
		expect(e.liveConnections()):toEqual(1)
		e.task.cancel(c)
		expect(e.liveConnections()):toEqual(0)
		s:Fire(1)
		e.scheduler.drain(20)
		assert(not got())
		clean(e)
		local out: { string } = {}
		for _, tag in { "first", "second" } do
			e.scheduler.spawnTagged(tag, function()
				table.insert(out, tostring(e.scheduler.context()) .. ":" .. tostring((s:Wait())))
			end)
		end
		e.scheduler.drain(20)
		s:Fire(7)
		expect(out):toEqual { "second:7", "first:7" }
		expect(e.liveConnections()):toEqual(0)
	end)

	it("scheduler block cleanup runs once on resume, cancel, sync resume and cleanup failure", function()
		local e, bump, n = we(), counter()
		local function sb(fn: (thread) -> (() -> ())?): (thread, () -> boolean)
			local done, isDone = flag()
			return e.task.spawn(function()
				e.scheduler.block(fn)
				done()
			end), isDone
		end
		local w, wDone = sb(const(bump))
		e.scheduler.resume(w)
		expect(n()):toBe(1)
		e.step(0)
		e.task.cancel(w)
		assert(wDone() and n() == 1)
		local c = sb(const(bump))
		e.task.cancel(c)
		e.task.cancel(c)
		assert(n() == 2 and #e.scheduler.failures == 0)
		local _, sDone = sb(function(t: thread)
			e.scheduler.resume(t)
			return bump
		end)
		e.step(0)
		assert(sDone() and n() == 3)
		local br = sb(const(raise "cleanup fixture failure"))
		e.task.cancel(br)
		assert(coroutine.status(br) == "dead" and #e.scheduler.failures == 1)
		expect(e.scheduler.failures[1]):toContain "cleanup fixture failure"
	end)

	it("cancels and releases delayed tasks from the scheduler", function()
		local e, bump, n = we(), counter()
		local d = e.task.delay(5, bump)
		expect(e.scheduler.pending()):toBe(1)
		e.task.cancel(d)
		expect(e.scheduler.pending()):toBe(0)
		e.step(10)
		expect(n()):toBe(0)
		for _ = 1, 200 do
			e.task.delay(1, bump)
		end
		e.step(1)
		assert(n() == 200 and e.scheduler.pending() == 0)
	end)

	it("propertyOf inspects declared callbacks while instance reads remain forbidden", function()
		local e, mk = we()
		local acc: { [string]: "read" | "write" | "callback" | "none" } = { OnInvoke = "callback" }
		e.defineClass("CallbackFixture", { super = "Instance", properties = { OnInvoke = false }, access = acc })
		local o, cb = mk "CallbackFixture", const(42)
		o.OnInvoke = cb
		expect(e.propertyOf(o, "OnInvoke") == cb):toBe(true)
		throws("you can only set the callback value", rd, o, "OnInvoke")
		e.fakeOn(o, "Handler", cb)
		expect(e.propertyOf(o, "Handler")):toBe(nil)
	end)

	it(
		"computed lookup supports dynamic getters, frozen caching, replacement, removal and inheritance changes",
		function()
			local dyn: { [string]: E.Computed } = setmetatable({}, {
				__index = function(_: unknown, k: string): E.Computed?
					return if k == "Folder.Count" then const(7) else nil
				end,
			})
			expect(E.create({ computed = dyn }).createInstance("Folder").Count):toEqual(7)
			local frz: { [string]: E.Computed } = { ["Folder.Count"] = const(1), ["Basis.Count"] = const(2) }
			local fe = E.create { computed = table.freeze(frz) }
			fe.defineClass("Basis", { super = "Folder", properties = { Count = 0 } })
			fe.defineClass("Probe", { super = "Folder", properties = { Count = 0 } })
			local fp = fe.createInstance "Probe"
			assert(fp.Count == 1)
			assert(fp.Count == 1)
			fe.defineClass("Probe", { super = "Basis", properties = { Count = 0 } }, { replace = true })
			expect(fe.createInstance("Probe").Count):toEqual(2)
			local comp: { [string]: E.Computed } = {}
			local e = E.create { computed = comp }
			e.defineClass("Probe", { super = "Folder", properties = { Count = 0 } })
			local p = e.createInstance "Probe"
			assert(p.Count == 0)
			comp["Folder.Count"] = const(1)
			assert(p.Count == 1)
			throws("read-only", wr, p, "Count", 2)
			local ent: { get: (Inst) -> unknown, writable: boolean? } = { get = const(nil), writable = true }
			comp["Folder.Count"] = ent
			p.Count = 2
			assert(p.Count == 2)
			ent.writable = false
			assert(p.Count == nil)
			comp["Folder.Count"] = nil
			p.Count = 3
			assert(p.Count == 3)
			comp["Basis.Count"] = const(4)
			e.defineClass("Probe", { super = "Basis", properties = { Count = 0 } }, { replace = true })
			expect(p.Count):toEqual(4)
		end
	)

	it("builtin gui classes, Animator tracks and plain function literal methods work", function()
		local e = R.testEnvironment {
			classes = {
				Gadget = {
					super = "Instance",
					methods = {
						Twice = function(_s: Inst, v: number): number
							return v * 2
						end,
						Missing = true,
					},
				},
			},
		}
		local mk = e.createInstance
		local fr = mk "Frame"
		fr.Size, fr.BackgroundColor3 = D.UDim2.fromOffset(10, 20), D.Color3.new(1, 0, 0)
		assert(fr.Position == D.UDim2.new() and mk("ScrollingFrame").CanvasPosition == D.Vector2.new())
		for _, n in { "UIListLayout", "ScrollingFrame", "TextBox", "CanvasGroup" } do
			assert(mk(n).ClassName == n)
		end
		local an, anim = mk "Animator", mk("Animation", { AnimationId = "rbxassetid://1" })
		local tr, seen: { string } = R.assertInstance(inv(an.LoadAnimation, an, anim)), {}
		sig(tr.Stopped):Connect(push(seen, "stopped"))
		sig(tr.Ended):Connect(push(seen, "ended"))
		inv(tr.Play, tr)
		inv(tr.AdjustSpeed, tr, 2)
		assert(tr.IsPlaying and tr.Speed == 2)
		inv(tr.Stop, tr)
		inv(tr.Stop, tr)
		assert(not tr.IsPlaying)
		expect(seen):toEqual { "stopped", "ended" }
		local g = mk "Gadget"
		expect(inv(g.Twice, g, 4)):toEqual(8)
	end)
	it("WaitForChild handles immediate hits, timeout validation, renames, arrival, timeout and cancellation", function()
		local e, _, fl = we()
		local badMsg = "illegal argument #2 (timeOut must be greater than 0)"
		local function wfc(p: Inst, t: number?, noArg: boolean?): (thread, () -> (Inst?, number))
			local got: Inst?, n = nil, 0
			return e.task.spawn(function()
				got = if noArg then p:WaitForChild "Ready" else p:WaitForChild("Ready", t)
				n += 1
			end),
				function(): (Inst?, number)
					return got, n
				end
		end
		local p = fl()
		for _, t in { 0, -1 } do
			throws(badMsg, p.WaitForChild, p, "Ready", t)
		end
		local ex = fl(p, "Ready")
		assert(p:WaitForChild("Ready", 1) == ex)
		throws(badMsg, p.WaitForChild, p, "Ready", 0)
		clean(e)
		local pR = fl()
		local rn, _, gR = fl(pR, "Other"), wfc(pR, 2)
		rn.Name = "Ready"
		e.step(0)
		assert(gR() == rn)
		clean(e)
		local pD = fl()
		local _, gD = wfc(pD, 2)
		local rem = fl(pD, "Other")
		rem.Parent, rem.Name = nil, "Ready"
		e.step(0)
		assert(gD() == nil)
		local add = fl(pD, "Other")
		add.Name = "Ready"
		e.step(0)
		assert(gD() == add)
		clean(e)
		local pDir = fl()
		local _, gDir = wfc(pDir, 10)
		fl(fl(pDir, "Other"), "Ready")
		e.step(1)
		assert(select(2, gDir()) == 0)
		local dir = fl(pDir, "Ready")
		e.step(0)
		local vDir, c2 = gDir()
		assert(vDir == dir and c2 == 1)
		clean(e)
		local pTo = fl()
		local _, gTo = wfc(pTo, 2)
		e.step(1)
		assert(select(2, gTo()) == 0)
		e.step(1)
		local vTo, nTo = gTo()
		assert(vTo == nil and nTo == 1)
		fl(pTo, "Ready")
		e.step(10)
		assert(select(2, gTo()) == 1)
		clean(e)
		local pN = fl()
		local _, gN = wfc(pN, nil)
		e.step(20)
		assert(gN() == nil)
		local lt = fl(pN, "Ready")
		e.step(0)
		assert(gN() == lt)
		clean(e)
		local ts: { number? } = { nil, 1 }
		for _, t in ts do
			local pC = fl()
			local th, gC = wfc(pC, t, t == nil)
			e.task.cancel(th)
			clean(e)
			if t == nil then
				fl(pC, "Ready")
				e.step(0)
			else
				e.step(1)
			end
			assert(select(2, gC()) == 0)
			clean(e)
		end
	end)
	it("create hooks, virtual time, defer depth, heartbeat and fault injection work deterministically", function()
		local e, mk, fl = we()
		local seen: { string } = {}
		local c = e.onCreate(function(o)
			table.insert(seen, o.ClassName)
		end)
		local w = mk("Widget", { fl() })
		w:Clone()
		c:Disconnect()
		fl()
		expect(seen):toEqual { "Folder", "Widget", "Widget", "Folder" }
		local te = we()
		local ord: { string }, dFn, deltas = {}, collect()
		te.heartbeat:Connect(dFn)
		te.task.delay(2, push(ord, "delay2"))
		te.task.delay(1, push(ord, "delay1"))
		te.task.defer(push(ord, "defer"))
		te.task.spawn(function()
			table.insert(ord, "spawn")
			te.task.wait(1.5)
			table.insert(ord, "waited")
		end)
		table.insert(ord, "sync")
		te.step(0)
		te.step(1)
		te.step(1)
		expect(ord):toEqual { "spawn", "sync", "defer", "delay1", "waited", "delay2" }
		expect(deltas):toEqual { 0, 1, 1 }
		assert(te.now() == 2)
		local hit, ran = flag()
		te.task.cancel(te.task.delay(1, hit))
		te.step(2)
		assert(not ran())
		te.task.defer(raise "deferred broke")
		te.step(0)
		assert(#te.scheduler.failures == 1)
		expect(te.scheduler.failures[1]):toContain "deferred broke"
		local de, lvl = we(), 0
		local function chain(k: number)
			lvl = k
			de.task.defer(chain, k + 1)
		end
		de.task.defer(chain, 1)
		de.step(0)
		assert(lvl == 80 and #de.scheduler.failures == 1)
		expect(de.scheduler.failures[1]):toContain "Maximum re-entrancy depth (80) exceeded calling task.defer"
		local lHit, later = flag()
		de.task.defer(lHit)
		de.step(0)
		assert(later())
		local fe, _, ffl = we()
		fe.failNext "setParent"
		throws("injected failure in setParent", fe.createInstance, "Folder", { Parent = fe.root })
		assert(ffl(fe.root).Parent == fe.root)
		fe.failNext("create", 2)
		fe.clearFailures()
		ffl()
	end)
end)

return nil
