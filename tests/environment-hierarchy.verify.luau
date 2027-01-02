--!strict

local Test = require "./harness"
local F = require "./lib/place-fixture"
local R = require "../src/roblox"
local D = require "../src/roblox/datatypes"
local E = require "../src/roblox/environment"
local States = require("../src/roblox/environment-nodes").states
local describe, it, expect = Test.describe, Test.it, Test.expect
local noop, const, inv, rec, sig, push = F.noop, F.const, F.invoke, F.record, F.sig, F.push
local wr, throws, we = F.write, F.throws, F.widgetEnv
local counter, flag, collect, raise = F.counter, F.flag, F.collect, F.raise
type Inst = E.Instance

describe("roblox test environment", function()
	it("a builtin class is redefined only on explicit request", function()
		local e, mk = we()
		local spec: E.ClassSpec = { super = "GuiObject", properties = { Extra = 1 } }
		throws('class "Frame" is already defined', e.defineClass, "Frame", spec, nil)
		e.defineClass("Frame", { super = "GuiObject", properties = { Extra = 1 } }, { replace = true })
		local f = mk "Frame"
		assert(f.Extra == 1 and f.Visible == true)
		e.defineClass("Fresh", { super = "Instance" }, { replace = true })
		expect(mk("Fresh").ClassName):toEqual "Fresh"
	end)

	it("a declared method needs a simulation or a configured fake and never invents a result", function()
		local e, mk = we()
		local w = mk "Widget"
		local ping = w.Ping
		assert(inv(w.Double, w, 4) == 8 and type(ping) == "function")
		throws("unsupported_method: Widget.Ping is declared but has no simulation or configured fake", inv, ping, w)
		local restore = e.fakeOn(w, "Ping", const "local pong")
		assert(inv(ping, w) == "local pong")
		restore()
		throws("unsupported_method: Widget.Ping", inv, ping, w)
		e.fake("Widget.Ping", const "pong")
		assert(inv(ping, w) == "pong" and inv(w.Ping, w) == "pong")
		local cfg = R.testEnvironment {
			classes = { Widget = { super = "Instance", methods = { Ping = true } } },
			fakes = { ["Widget.Ping"] = const(7) },
		}
		local cw = cfg.createInstance "Widget"
		expect(inv(cw.Ping, cw)):toEqual(7)
	end)

	it("opt-in defaults preserve false and allocate fresh property values per instance", function()
		local e = R.testEnvironment {
			classes = { Record = { super = "Instance", properties = { Data = {} } } },
			defaultProperty = function(_c: string, p: string, fb: unknown): unknown
				return if p == "Visible" then false elseif p == "Data" then {} else fb
			end,
		}
		assert(e.createInstance("Frame").Visible == false)
		local a, b = e.createInstance "Record", e.createInstance "Record"
		rec(a.Data).Key = "first"
		assert(rec(b.Data).Key == nil and a.Name == "Record")
	end)

	it("opt-in validation rejects writes before mutation and distinguishes engine-side poke", function()
		local e = R.testEnvironment {
			classes = { Record = { super = "Instance", properties = { Count = 0, Label = "" } } },
			validateProperty = function(_c: string, p: string, v: unknown, op: "set" | "poke")
				if p == "Count" and type(v) ~= "number" then
					error "Count requires a number"
				elseif p == "Label" then
					assert(type(v) == "string", "Label requires a string")
					assert(op ~= "set", "Label is read-only")
				end
			end,
		}
		local item, bump, n = e.createInstance "Record", counter()
		item.Changed:Connect(bump)
		throws("Count requires a number", wr, item, "Count", "wrong")
		throws("Label is read-only", wr, item, "Label", "wrong")
		assert(item.Count == 0 and item.Label == "" and n() == 0)
		e.poke(item, "Label", "engine")
		throws("Label requires a string", e.poke, item, "Label", false)
		assert(item.Label == "engine" and n() == 1)
	end)

	it("Parent validation preserves ancestry safety and rejects a move before its events", function()
		local forb: Inst? = nil
		local e = R.testEnvironment {
			validateProperty = function(_c: string, p: string, v: unknown)
				assert(not (p == "Parent" and v == forb), "destination refused")
			end,
		}
		local prev, bump, n = e.createInstance "Folder", counter()
		forb = e.createInstance "Folder"
		local br = e.createInstance("Folder", { Parent = prev })
		prev.DescendantRemoving:Connect(bump)
		br.AncestryChanged:Connect(bump)
		throws("destination refused", wr, br, "Parent", forb)
		throws("own ancestor", wr, br, "Parent", br)
		assert(br.Parent == prev and n() == 0)
	end)

	it("explicit fixture methods supply measurement, focus and style behavior", function()
		local e, mk = we()
		e.defineClass("TextService", { super = "Instance", methods = { GetTextSize = true } })
		e.fake("TextService.GetTextSize", function(_s: Inst, t: string, sz: number): D.Vector2Value
			return D.Vector2.new(#t * sz, sz)
		end)
		e.defineClass("FixtureControl", {
			super = "Widget",
			properties = { CanFocus = true, HasFocus = false, Style = "plain" },
			methods = {
				CaptureFocus = function(s: Inst)
					assert(s.CanFocus, "focus is disabled")
					s.HasFocus = true
				end,
				ApplyStyle = function(s: Inst, st: string)
					s.Style = st
				end,
			},
		})
		local svc = mk "TextService"
		assert(inv(svc.GetTextSize, svc, "abc", 2) == D.Vector2.new(6, 2))
		local ctl = mk("FixtureControl", { Label = "source", CanFocus = false })
		throws("focus is disabled", inv, ctl.CaptureFocus, ctl)
		ctl.CanFocus = true
		inv(ctl.CaptureFocus, ctl)
		inv(ctl.ApplyStyle, ctl, "accent")
		local cp = assert(ctl:Clone())
		assert(ctl.HasFocus and cp ~= ctl and cp.Parent == nil and cp.Label == "source" and cp.Style == "accent")
		cp.Label = "copy"
		expect(ctl.Label):toEqual "source"
	end)

	it("signals fire LIFO, honor mid-fire disconnect, isolate errors, DisconnectAll and track counts", function()
		local e, mk = we()
		local s, ord: { string } = e.newSignal(), {}
		local second: R.Connection
		s:Connect(push(ord, "first"))
		second = s:Connect(push(ord, "second"))
		s:Connect(function()
			table.insert(ord, "third")
			second:Disconnect()
		end)
		s:Fire()
		expect(ord):toEqual { "third", "first" }
		assert(not second.Connected and e.liveConnections() == 2)
		local hit, reached = flag()
		local es = e.newSignal()
		es:Connect(raise "handler broke")
		es:Connect(hit)
		es:Fire()
		assert(reached())
		expect(e.errors[1]):toContain "handler broke"
		local ds, bump, n = e.newSignal(), counter()
		local c = ds:Connect(bump)
		ds:DisconnectAll()
		ds:DisconnectAll()
		c:Disconnect()
		ds:Fire()
		assert(not c.Connected and n() == 0)
		s:DisconnectAll()
		es:DisconnectAll()
		assert(e.liveConnections() == 0)
		local w = mk "Widget"
		local h, cb, cn = e.signalOf(w, "Pinged"), counter()
		assert(h.connections() == 0)
		local wc = sig(w.Pinged):Connect(cb)
		h.fire()
		h.fire()
		assert(cn() == 2 and h.connections() == 1 and h.fires() == 2)
		wc:Disconnect()
		assert(h.connections() == 0)
		throws("not a valid member", e.signalOf, w, "Missing")
	end)

	it("reparenting reports child events and Destroy locks, disconnects and cascades", function()
		local e, mk, fl = we()
		local par, seen: { string }, bump, n = fl(e.root), {}, counter()
		par.ChildAdded:Connect(function(c: Inst)
			table.insert(seen, "added " .. tostring(c.Name))
		end)
		par.ChildRemoved:Connect(function(c: Inst)
			table.insert(seen, "removed " .. tostring(c.Name))
		end)
		local ch = mk("Widget", { Name = "w", Parent = par })
		local gc = fl(ch, "g")
		ch.Destroying:Connect(bump)
		assert(e.liveObjects() ~= 0)
		ch:Destroy()
		expect(seen):toEqual { "added w", "removed w" }
		assert(n() == 1 and not e.isAlive(ch) and not e.isAlive(gc) and ch.Parent == nil)
		throws("locked", wr, ch, "Parent", par)
		ch:Destroy()
		expect(#par:GetChildren()):toEqual(0)
	end)

	it("subtree parenting notifies every gained ancestor after the final parent is visible", function()
		local e, _, fl = we()
		local dst, br = fl(e.root), fl()
		local ch = fl(br)
		local lf = fl(ch)
		local added: { Inst }, rAdd, rList = {}, collect()
		local anc: { { Inst? } } = {}
		dst.DescendantAdded:Connect(function(o: Inst)
			assert(br.Parent == dst and o:IsDescendantOf(dst))
			table.insert(added, o)
		end)
		e.root.DescendantAdded:Connect(rAdd)
		for _, o in { br, ch, lf } do
			o.AncestryChanged:Connect(function(mv: Inst, p: Inst?)
				assert(br.Parent == p)
				table.insert(anc, { o, mv, p })
			end)
		end
		br.Parent = dst
		assert(#added == 3 and #rList == 3 and #anc == 3)
		for _, o in { br, ch, lf } do
			assert(table.find(added, o) ~= nil and table.find(rList, o) ~= nil)
		end
		for _, row in anc do
			assert(row[2] == br and row[3] == dst)
		end
		br.Parent = dst
		assert(#anc == 3 and #e.errors == 0)
	end)

	it("reparenting removes the subtree before mutation and notifies only lost or gained ancestors", function()
		local e, _, fl = we()
		local com = fl(e.root)
		local prev, dst = fl(com), fl(com)
		local br = fl(prev)
		local ch = fl(br)
		local rems: { Inst }, ev: { string } = {}, {}
		local addFn, adds = collect()
		local shBump, shN = counter()
		prev.DescendantRemoving:Connect(function(o: Inst)
			assert(br.Parent == prev and ch.Parent == br and o:IsDescendantOf(prev))
			table.insert(rems, o)
			table.insert(ev, "removing")
			throws("locked", wr, o, "Parent", e.root)
		end)
		prev.ChildRemoved:Connect(function(o: Inst)
			assert(o == br and o.Parent == dst and prev:FindFirstChild(tostring(br.Name)) == nil)
			table.insert(ev, "removed")
		end)
		dst.ChildAdded:Connect(function(o: Inst)
			assert(o == br and o.Parent == dst)
		end)
		dst.DescendantAdded:Connect(addFn)
		for _, a in { com, e.root } do
			a.DescendantRemoving:Connect(shBump)
			a.DescendantAdded:Connect(shBump)
		end
		br.Parent = dst
		assert(rems[1] == br and rems[2] == ch and #rems == 2 and #adds == 2 and shN() == 0 and #e.errors == 0)
		expect(ev):toEqual { "removing", "removing", "removed" }
	end)

	it("a removal handler cannot redirect the move and unparenting preserves descendants", function()
		local e, _, fl = we()
		local prev, dst, bump, n = fl(), fl(), counter()
		local br = fl(prev)
		prev.DescendantRemoving:Connect(function(o: Inst)
			o.Parent = e.root
		end)
		prev.DescendantRemoving:Connect(function(o: Inst)
			assert(o == br and o.Parent == prev)
			bump()
		end)
		br.Parent = dst
		assert(br.Parent == dst and n() == 1 and #e.errors == 1)
		expect(e.errors[1]):toContain "locked"
		local ue, _, ufl = we()
		local ub, ubump, un = ufl(ue.root), counter()
		local uc = ufl(ub)
		uc.AncestryChanged:Connect(function(mv: Inst, p: Inst?)
			assert(mv == ub and p == nil and ub.Parent == nil and uc.Parent == ub)
			ubump()
		end)
		ub.Parent, ub.Parent = nil, nil
		assert(un() == 1 and ue.isAlive(uc) and #ue.errors == 0)
	end)

	it("destroy and ClearAllChildren remove subtrees cleanly and track live objects and connections", function()
		local e, mk, fl = we()
		local br = fl(e.root)
		local ch = fl(br)
		local lf = fl(ch)
		local rems: { Inst }, dBump, dN = {}, counter()
		local c1 = br.Destroying:Connect(function()
			assert(br.Parent == e.root)
			dBump()
			br:Destroy()
		end)
		local c2 = ch.AncestryChanged:Connect(noop)
		local c3 = e.root.DescendantRemoving:Connect(function(o: Inst)
			assert(br.Parent == e.root and o:IsDescendantOf(e.root))
			table.insert(rems, o)
		end)
		local c4 = e.root.ChildRemoved:Connect(function(o: Inst)
			assert(o == br and o.Parent == nil and #rems == 3)
		end)
		br:Destroy()
		br:Destroy()
		assert(#rems == 3 and rems[1] == br and table.find(rems, ch) ~= nil and table.find(rems, lf) ~= nil)
		assert(
			dN() == 1 and not c1.Connected and not c2.Connected and e.liveObjects() == 0 and e.liveConnections() == 2
		)
		for _, c in { c1, c2, c3, c4 } do
			c:Disconnect()
		end
		assert(e.liveConnections() == 0 and #e.errors == 0)
		local par = fl()
		local f1, f2 = fl(par), fl(par)
		local clf, clr: { Inst } = fl(f1), {}
		local cc = clf.Destroying:Connect(noop)
		par.DescendantRemoving:Connect(function(o: Inst)
			assert(o:IsDescendantOf(par))
			table.insert(clr, o)
		end)
		par:ClearAllChildren()
		par:ClearAllChildren()
		assert(#clr == 3 and assert(table.find(clr, f1)) < assert(table.find(clr, clf)))
		assert(not e.isAlive(f1) and not e.isAlive(f2) and not e.isAlive(clf) and not cc.Connected)
		assert(e.liveObjects() == 1 and e.liveConnections() == 1 and #par:GetChildren() == 0 and #e.errors == 0)
		par:Destroy()
		local bef, w = e.liveObjects(), mk("Widget", { Parent = e.root })
		sig(w.Pinged):Connect(noop)
		w:GetPropertyChangedSignal("Label"):Connect(noop)
		assert(e.liveObjects() == bef + 1 and e.liveConnections() == 2)
		w:Destroy()
		assert(e.liveObjects() == bef and e.liveConnections() == 0)
	end)
end)

describe("child names in large parents", function()
	local NAMES = { "a", "b", "c", "d", "Folder" }
	local changes: { (child: Inst, away: Inst) -> () } = {
		function(child)
			child.Name = "d"
		end,
		function(child)
			child:ResetPropertyToDefault "Name"
		end,
		function(child, away)
			child.Parent = away
		end,
		function(child)
			child.Parent = nil
		end,
		function(child)
			child:Destroy()
		end,
	}
	local function agree(parent: Inst)
		for _, name in NAMES do
			local first: Inst? = nil
			for _, child in parent:GetChildren() do
				first = first or (if child.Name == name then child else nil)
			end
			for _ = 1, 3 do
				assert(parent:FindFirstChild(name) == first and (first == nil or parent:WaitForChild(name) == first))
			end
		end
	end
	local function filled(fl: (Inst?, string?) -> Inst, parent: Inst, count: number): Inst
		local box = fl(parent)
		for i = 1, count do
			fl(box, NAMES[i % 3 + 1])
			agree(box)
		end
		return box
	end

	it("finds the first child in order after every change on both sides of the index threshold", function()
		local e, _, fl = we()
		local box, away = filled(fl, e.root, 20), filled(fl, e.root, 14)
		for round = 1, 3 do
			for _, change in changes do
				change(box:GetChildren()[round], away)
				agree(box)
				agree(away)
			end
		end
		assert(#box:GetChildren() == 11 and #away:GetChildren() == 17)
	end)

	it("keeps lookups correct during and after callbacks that look up names mid-move", function()
		local e, _, fl = we()
		local box, away, order: { string } = filled(fl, e.root, 20), filled(fl, e.root, 16), {}
		for _, parent in { box, away } do
			for _, event in { "DescendantRemoving", "ChildRemoved", "DescendantAdded", "ChildAdded" } do
				sig(parent[event]):Connect(function()
					table.insert(order, event)
					agree(box)
					agree(away)
				end)
			end
		end
		for _, change in changes do
			change(box:GetChildren()[1], away)
			agree(box)
			agree(away)
		end
		expect(e.errors):toEqual {}
		local left = { "DescendantRemoving", "ChildRemoved" }
		expect(order):toEqual { left[1], left[2], "DescendantAdded", "ChildAdded", left[1], left[2], left[1], left[2] }
	end)

	it("drops a name index only when its own parent changes", function()
		local e, _, fl = we()
		local _, _, foreign = we()
		local box, away = filled(fl, e.root, 18), fl(e.root)
		local kept, leaf = States[box].nameIndex, fl(fl(e.root))
		leaf.Name, leaf.Parent = "a", away
		leaf:Destroy()
		foreign(foreign(), "a").Name = "b"
		agree(box)
		assert(type(kept) == "table" and States[box].nameIndex == kept)
		for _, change in changes do
			change(box:GetChildren()[1], away)
			assert(States[box].nameIndex == nil)
			agree(box)
		end
	end)
end)

return nil
