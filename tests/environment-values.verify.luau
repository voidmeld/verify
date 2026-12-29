--!strict

local Test = require "./harness"
local F = require "./lib/place-fixture"
local R = require "../src/roblox"
local D = require "../src/roblox/datatypes"
local E = require "../src/roblox/environment"
local describe, it, expect = Test.describe, Test.it, Test.expect
local noop, inv, sig, push = F.noop, F.invoke, F.sig, F.push
local rd, wr, throws, we = F.read, F.write, F.throws, F.widgetEnv
local counter, collect = F.counter, F.collect
type Inst = E.Instance

describe("roblox test environment", function()
	it("property changes and engine-side poke fire only on change", function()
		local e, mk = we()
		local w, addF, fired = mk "Widget", collect()
		w:GetPropertyChangedSignal("Count"):Connect(push(fired, "count"))
		w.Changed:Connect(addF)
		w.Count, w.Count, w.Count = 1, 1, 2
		expect(fired):toEqual { "Count", "count", "Count", "count" }
		local fr, bump, n = mk "Frame", counter()
		fr:GetPropertyChangedSignal("Visible"):Connect(bump)
		e.poke(fr, "Visible", false)
		e.poke(fr, "Visible", false)
		e.poke(fr, "Visible", true)
		expect(n()):toEqual(2)
	end)

	it("attributes validate names, limits and supported value types", function()
		local e = R.testEnvironment { limits = { attributeNameLength = 8, attributeStringLength = 50 } }
		local fl = e.createInstance "Folder"
		fl:SetAttribute("Short", "ok")
		assert(fl:GetAttribute "Short" == "ok")
		local bads: { { unknown } } = {
			{ "ThisNameIsTooLong", 1, "longer than 8 characters" },
			{ "Long", string.rep("x", 51), "longer than 50 characters" },
			{ "Bad", {}, "cannot hold a table" },
			{ "bad name", 1, "alphanumeric" },
		}
		for _, r in bads do
			throws(F.asString(r[3]), fl.SetAttribute, fl, F.asString(r[1]), r[2])
		end
		local ch: { string } = {}
		fl:GetAttributeChangedSignal("Short"):Connect(function()
			table.insert(ch, tostring(fl:GetAttribute "Short"))
		end)
		fl:SetAttribute("Short", "two")
		fl:SetAttribute("Short", "two")
		expect(ch):toEqual { "two" }
		local te = R.testEnvironment()
		local t = te.createInstance "Folder"
		local val: { [string]: unknown } = {
			Position = D.Vector3.new(1, 2, 3),
			Range = D.NumberRange.new(1, 2),
			Frame = D.CFrame.new(0, 1, 2),
			Size = D.UDim2.new(0, 1, 0, 2),
			Info = D.TweenInfo.new(1),
			Item = D.Enum.Material.Plastic,
			Other = te.createInstance "Folder",
		}
		for k, v in val do
			t:SetAttribute(k, v)
		end
		t:SetAttribute("Cleared", nil)
		assert(
			t:GetAttribute "Position" == D.Vector3.new(1, 2, 3)
				and D.typeName(t:GetAttribute "Info") == "TweenInfo"
				and D.typeName(t:GetAttribute "Range") == "NumberRange"
		)
		local badT: { { unknown } } = {
			{ {}, "cannot hold a table" },
			{ noop, "cannot hold a function" },
			{ buffer.create(1), "cannot hold a buffer" },
		}
		for _, b in badT do
			throws(F.asString(b[2]), t.SetAttribute, t, "Bad", b[1])
		end
		expect(t:GetAttribute "Bad"):toBe(nil)
	end)

	it("finds, names, relates and snapshots instances with children in array part", function()
		local e, mk, fl = we()
		local a = fl(e.root, "a")
		local b = mk("Part", { Name = "b", Parent = a })
		assert(
			a:FindFirstChild "b" == b
				and e.root:FindFirstChild("b", true) == b
				and b:GetFullName() == "a.b"
				and b:IsDescendantOf(e.root)
		)
		assert(
			b:FindFirstAncestor "a" == a
				and a:FindFirstChildWhichIsA "BasePart" == b
				and a:FindFirstChildOfClass "BasePart" == nil
				and #e.root:GetDescendants() == 2
		)
		throws("own ancestor", wr, a, "Parent", b)
		local p1, p2 = mk("Part", { Name = "a", Anchored = true }), mk("Part", { Name = "b" })
		local m = mk("Model", { Name = "m", p1, p2, Parent = e.root })
		m:SetAttribute("Tag", "x")
		local v = e.snapshot(m)
		assert(
			#m:GetChildren() == 2 and p1.Parent == m and m.Parent == e.root and R.isInstance(m) and not R.isInstance {}
		)
		assert(v.className == "Model" and v.children[1].name == "a" and v.children[1].properties.Anchored == true)
		expect(v.attributes):toEqual { Tag = "x" }
	end)

	it("datatypes compare by value and report their type name and CFrame components", function()
		local V2, V3, C3, U, U2, CF, tn = D.Vector2, D.Vector3, D.Color3, D.UDim, D.UDim2, D.CFrame, D.typeName
		local fr, sz = CF.new(1, 2, 3) * CF.Angles(0, math.pi / 2, 0), U2.new(0.5, 3, 1, 4)
		local _, _, _, tr = D.readCFrame(CF.new(1, 2, 3, 0, 0, 1, 0, 1, 0, -1, 0, 0))
		local x, y, z, rot = D.readCFrame(fr)
		assert(V2.new(1, 2) == V2.new(1, 2) and V3.new(1, 2, 3) ~= V3.new(1, 2, 4))
		assert(C3.new(0.5, 0, 1) == C3.new(0.5, 0, 1) and U.new(1, 2) == U.new(1, 2))
		assert(U2.fromOffset(3, 4) == U2.new(0, 3, 0, 4) and U2.fromScale(1, 1) ~= U2.fromOffset(1, 1))
		assert(fr == CF.new(1, 2, 3) * CF.Angles(0, math.pi / 2, 0) and tn(U2.new()) == "UDim2")
		assert(
			sz.X == U.new(0.5, 3)
				and sz.Width == sz.X
				and sz.Height == sz.Y
				and U2.new(U.new(0.5, 3), U.new(1, 4)) == sz
				and sz.Y.Offset == 4
		)
		assert(
			tr[3] == 1
				and tr[7] == -1
				and tn(fr) == "CFrame"
				and tn(5) == nil
				and x == 1
				and y == 2
				and z == 3
				and #rot == 9
		)
		assert(select("#", fr:GetComponents()) == 12 and R.typeName(V3.new()) == "Vector3")
	end)
	it("lets a class override a builtin with its own method", function()
		local e, mk, fl = we()
		local n = 0
		e.defineClass("Probe", {
			super = "Instance",
			methods = {
				Clone = function(): number
					n += 1
					return n
				end,
			},
		})
		local p = mk "Probe"
		assert(inv(p.Clone, p) == 1 and n == 1 and fl():Clone() ~= nil)
	end)
	it("clones archivable trees and remaps only internal instance references", function()
		local e, mk, fl = we()
		e.defineClass("Link", { super = "Instance", properties = { Target = false } })
		local root, ext = mk "Model", fl()
		local c1, ex, c2 =
			mk("Link", { Parent = root }),
			mk("Folder", { Parent = root, Archivable = false }),
			mk("Link", { Parent = root, Target = ext })
		c1.Target, root.PrimaryPart = c2, c1
		c1:SetAttribute("Count", 3)
		c1:AddTag "selected"
		local cl = assert(root:Clone())
		local ch = cl:GetChildren()
		assert(
			#ch == 2 and cl.Parent == nil and cl.PrimaryPart == ch[1] and ch[1].Target == ch[2] and ch[2].Target == ext
		)
		assert(ch[1]:GetAttribute "Count" == 3 and ch[1]:HasTag "selected")
		ch[1]:RemoveTag "selected"
		assert(c1:HasTag "selected" and ex:Clone() == nil)
		cl:Destroy()
		expect(e.isAlive(c1)):toEqual(true)
	end)
	it("recursive class lookup and ancestor lookup distinguish inheritance", function()
		local e, mk, fl = we()
		e.defineClass("Special", { super = "Widget" })
		local p = mk("Special", { Parent = e.root })
		local c = mk("Special", { Parent = fl(p) })
		assert(p:FindFirstChildWhichIsA "Widget" == nil and p:FindFirstChildWhichIsA("Widget", true) == c)
		assert(
			c:FindFirstAncestorWhichIsA "Widget" == p
				and c:FindFirstAncestorOfClass "Widget" == nil
				and c:FindFirstAncestorOfClass "Special" == p
		)
	end)
	it("creates declared classes with inherited defaults and resolves child vs member access", function()
		local e, mk, fl = we()
		local w = mk("Widget", { Label = "go" })
		assert(w.ClassName == "Widget" and w.Name == "Widget" and w.Label == "go" and w.Count == 0 and w:IsA "Instance")
		throws('Unable to create an Instance of type "Missing"', mk, "Missing", nil)
		throws('Unable to create an Instance of type "Instance"', mk, "Instance", nil)
		throws('Lable is not a valid member of Widget "Widget"', wr, w, "Lable", "x")
		local p = mk("Widget", { Label = "own", Parent = e.root })
		local f1, _, ot = fl(p, "Slot"), fl(p, "Slot"), fl(p, "Other")
		assert(
			p.Slot == f1
				and p["Other"] == ot
				and p:FindFirstChild "Slot" == f1
				and p:FindFirstChild "Absent" == nil
				and p:WaitForChild "Slot" == f1
		)
		throws('Absent is not a valid member of Widget "Widget"', rd, p, "Absent")
		throws('Slot is not a valid member of Widget "Widget"', wr, p, "Slot", fl())
		for _, m in { "Label", "Pinged", "Double", "Destroy" } do
			fl(p, m)
		end
		assert(
			p.Label == "own"
				and sig(p.Pinged).Connect ~= nil
				and inv(p.Double, p, 1) == 2
				and type(p.Destroy) == "function"
				and p.ClassName == "Widget"
		)
		local ew, ch = mk("Widget", { Parent = e.root }), fl(p, "Before")
		assert(p.Before == ch)
		ch.Name = "After"
		assert(p.After == ch)
		throws("Before is not a valid member", rd, p, "Before")
		ch.Parent = ew
		throws("After is not a valid member", rd, p, "After")
		assert(ew.After == ch)
		ch:Destroy()
		throws("After is not a valid member", rd, ew, "After")
	end)
	it("retains unobserved property, attribute, event and hierarchy fires and materializes signals mid-fire", function()
		local e, mk, fl = we()
		local w = mk "Widget"
		w.Count, w.Count = 1, 2
		w:SetAttribute("Probe", 1)
		e.fire(w, "Pinged", "before")
		local ch, at, pg = w:GetPropertyChangedSignal "Count", w:GetAttributeChangedSignal "Probe", sig(w.Pinged)
		assert(
			e.firesOf(ch) == 2
				and e.firesOf(at) == 1
				and e.signalOf(w, "Pinged").fires() == 1
				and e.liveConnections() == 0
		)
		local calls: { string } = {}
		ch:Connect(push(calls, "property"))
		at:Connect(push(calls, "attribute"))
		local c = pg:Connect(function(v: unknown)
			table.insert(calls, tostring(v))
		end)
		expect(calls):toEqual {}
		w.Count = 3
		w:SetAttribute("Probe", 2)
		e.fire(w, "Pinged", "after")
		assert(e.firesOf(ch) == 3)
		expect(calls):toEqual { "property", "attribute", "after" }
		w:Destroy()
		assert(not c.Connected and e.liveConnections() == 0 and e.signalOf(w, "Destroying").fires() == 1)
		local mid, changes: { string } = mk "Widget", {}
		mid.Count = 1
		mid.Changed:Connect(function(prop: string)
			assert(e.firesOf(mid:GetPropertyChangedSignal "Count") == 1)
			mid:GetPropertyChangedSignal("Count"):Connect(push(changes, prop))
		end)
		mid.Count = 2
		assert(e.firesOf(mid:GetPropertyChangedSignal "Count") == 2)
		expect(changes):toEqual { "Count" }
		local par = fl()
		local chi = fl(par)
		chi.Parent = nil
		assert(e.signalOf(par, "ChildAdded").fires() == 1 and e.signalOf(par, "ChildRemoved").fires() == 1)
		assert(e.signalOf(par, "DescendantAdded").fires() == 1 and e.signalOf(par, "DescendantRemoving").fires() == 1)
		assert(
			e.signalOf(chi, "AncestryChanged").fires() == 2 and e.firesOf(chi:GetPropertyChangedSignal "Parent") == 2
		)
		chi:Destroy()
		expect(e.signalOf(chi, "Destroying").fires()):toEqual(1)
	end)
end)

it("descendant registration order survives moves within an ancestor and advances after reentry", function()
	local e = E.create()
	local function fl(p: Inst?): Inst
		return e.createInstance("Folder", { Parent = p })
	end
	local root = fl()
	local a, b = fl(root), fl(root)
	local ch, peer = fl(a), fl(b)
	local reg = assert(e.descendantOrderOf(root, ch))
	assert(reg < assert(e.descendantOrderOf(root, peer)))
	ch.Parent = b
	assert(e.descendantOrderOf(root, ch) == reg and e.descendantOrderOf(a, ch) == nil)
	assert(assert(e.descendantOrderOf(b, ch)) > assert(e.descendantOrderOf(b, peer)))
	e.failNext "setParent"
	throws("", wr, ch, "Parent", a)
	assert(e.descendantOrderOf(root, ch) == reg)
	b.Parent = nil
	assert(e.descendantOrderOf(root, ch) == nil)
	b.Parent = root
	assert(assert(e.descendantOrderOf(root, ch)) > reg)
	ch:Destroy()
	assert(e.descendantOrderOf(root, ch) == nil)
	root:Destroy()
end)

return nil
