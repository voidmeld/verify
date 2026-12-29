--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Kit = require "./lib/style-fixture"
local fixture = Kit.fixture

it("sheet edits update linked geometry and values without measuring independent trees", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	f.set(b.rule, "BackgroundTransparency", 0.25)
	f.ui.styled(b.frame, "BackgroundTransparency")
	f.settle()
	local epoch = f.env.layoutEpoch()
	f.resize(a.rule, 240, 120)
	f.set(a.rule, "BackgroundTransparency", 0.5)
	f.lays(a.frame, 240, 120)
	expect(f.ui.styled(a.frame, "BackgroundTransparency")):toBe(0.5)
	expect(f.ui.styled(b.frame, "BackgroundTransparency")):toBe(0.25)
	expect(f.selectors[b.rule] or 0):toBe(0)
	expect((f.reads[a.frame] or 0) > 0):toBe(true)
	expect(f.reads[b.frame] or 0):toBe(0)
	expect(f.env.layoutEpoch()):toBe(epoch)
	f.settle()
	a.rule.Selector = ".selected"
	f.lays(a.frame, 0, 0)
	expect(f.reads[b.frame] or 0):toBe(0)
	a.frame:AddTag "selected"
	f.lays(a.frame, 240, 120)
	local higher = f.env.createInstance("StyleRule", { Parent = a.sheet, Selector = "Frame", Priority = 1 })
	f.resize(higher, 300, 80)
	f.lays(a.frame, 300, 80)
	a.rule.Priority = 2
	f.lays(a.frame, 240, 120)
	expect(f.reads[b.frame] or 0):toBe(0)
end)

it("nested independent links retain their measurements when the outer sheet changes", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	b.link.Parent = b.frame
	b.frame.Parent = a.root
	local child = f.env.createInstance("Frame", { Parent = b.frame })
	f.settle()
	f.resize(a.rule, 240, 120)
	f.lays(a.frame, 240, 120)
	f.sized(b.frame, 200, 100)
	f.sized(child, 200, 100)
	expect(f.reads[b.frame] or 0):toBe(0)
	expect(f.reads[child] or 0):toBe(0)
end)

it("detached rules and tokens stay inert until attachment or linking", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	f.settle()
	local epoch = f.env.layoutEpoch()
	local sheet = f.env.createInstance "StyleSheet"
	local rule = f.env.createInstance("StyleRule", { Selector = "Frame", Parent = sheet })
	f.env.method(rule, "SetProperties")(rule, { Size = "$Extent", BackgroundTransparency = 0.5 })
	sheet:SetAttribute("Extent", f.types.UDim2.fromOffset(320, 90))
	f.layout.step()
	expect(f.reads[a.frame] or 0):toBe(0)
	expect(f.reads[b.frame] or 0):toBe(0)
	expect(f.env.layoutEpoch()):toBe(epoch)
	a.link.StyleSheet = sheet
	f.lays(a.frame, 320, 90)
	expect(f.ui.styled(a.frame, "BackgroundTransparency")):toBe(0.5)
	f.settle()
	sheet:SetAttribute("Extent", f.types.UDim2.fromOffset(360, 110))
	f.lays(a.frame, 360, 110)
	expect(f.reads[b.frame] or 0):toBe(0)
	b.sheet:SetAttribute("Extent", f.types.UDim2.fromOffset(420, 140))
	rule.Priority = 1
	rule.Parent = b.sheet
	f.lays(a.frame, 0, 0)
	f.lays(b.frame, 420, 140)
	f.settle()
	rule.Parent = nil
	f.lays(b.frame, 200, 100)
	expect(f.reads[a.frame] or 0):toBe(0)
	f.resize(rule, 180, 70)
	rule.Parent = sheet
	f.lays(a.frame, 180, 70)
end)

it("links and scope reparenting invalidate their old and new trees", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	f.resize(b.rule, 300, 150)
	f.settle()
	a.link.StyleSheet = nil
	f.lays(a.frame, 0, 0)
	expect(f.reads[b.frame] or 0):toBe(0)
	a.link.StyleSheet = a.sheet
	a.link.Parent = a.frame
	f.lays(a.frame, 200, 100)
	a.link.Parent = nil
	a.frame.Parent = b.root
	f.lays(a.frame, 300, 150)
	a.frame.Parent = a.root
	a.link.Parent = a.root
	f.lays(a.frame, 200, 100)
	a.link:Destroy()
	f.lays(a.frame, 0, 0)
end)

it("ancestor selectors and tags refresh descendant geometry within their scope", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	a.rule.Selector = ".active >> Frame"
	local child = f.env.createInstance("Frame", { Parent = a.frame })
	f.settle()
	a.frame:AddTag "active"
	f.lays(child, 200, 100)
	expect(f.reads[b.frame] or 0):toBe(0)
	a.frame:RemoveTag "active"
	f.lays(child, 0, 0)
	a.rule.Selector = "#Named >> Frame"
	a.frame.Name = "Named"
	f.lays(child, 200, 100)
	a.frame.Name = "Other"
	f.lays(child, 0, 0)
	expect(f.reads[b.frame] or 0):toBe(0)
end)

it("transition edits preserve motion and watches without measuring other sheets", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	local fires = 0
	f.env.connect(f.env.method(a.frame, "GetStyledPropertyChangedSignal")(a.frame, "Size"), function()
		fires += 1
	end)
	f.env.method(a.rule, "SetPropertyTransitions")(a.rule, {
		Size = f.types.TweenInfo.new(1, f.types.Enum.EasingStyle.Linear),
	})
	f.settle()
	f.resize(a.rule, 400, 200)
	f.env.step(0.5)
	f.lays(a.frame, 300, 150)
	expect(fires > 0):toBe(true)
	expect(f.reads[b.frame] or 0):toBe(0)
	f.resize(a.rule, 500, 250)
	f.env.step(0.5)
	f.lays(a.frame, 400, 200)
	f.env.step(0.5)
	f.lays(a.frame, 500, 250)
	f.env.method(a.rule, "SetPropertyTransition")(a.rule, "Size", nil)
	f.env.method(a.rule, "SetDefaultPropertyTransition")(a.rule, f.types.TweenInfo.new(0))
	f.resize(a.rule, 220, 110)
	f.lays(a.frame, 220, 110)
	expect(f.reads[b.frame] or 0):toBe(0)
end)

it("derive dependencies propagate transitively with cycle protection and retain resolution limits", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	local base = f.env.createInstance "StyleSheet"
	local middle = f.env.createInstance "StyleSheet"
	local edge = f.env.createInstance("StyleDerive", { Parent = a.sheet, StyleSheet = middle })
	f.env.method(middle, "SetDerives")(middle, { base })
	f.settle()
	local before = f.env.layoutStamp(a.frame)
	base:SetAttribute("Token", 10)
	expect(f.env.layoutStamp(a.frame) > before):toBe(true)
	f.layout.step()
	expect(f.reads[b.frame] or 0):toBe(0)
	f.env.method(base, "SetDerives")(base, { a.sheet })
	local detached = f.env.createInstance "StyleSheet"
	detached:SetAttribute("Unrelated", 1)
	f.settle()
	before = f.env.layoutStamp(a.frame)
	base:SetAttribute("Token", 20)
	expect(f.env.layoutStamp(a.frame) > before):toBe(true)
	f.env.method(base, "SetDerives")(base, {})
	edge.StyleSheet = nil
	f.settle()
	before = f.env.layoutStamp(a.frame)
	base:SetAttribute("Token", 30)
	expect(f.env.layoutStamp(a.frame)):toBe(before)
	edge.StyleSheet = middle
	f.env.method(a.sheet, "SetDerives")(a.sheet, { base })
	expect((pcall(f.ui.styled, a.frame, "Size"))):toBe(false)
	f.env.method(a.sheet, "SetDerives")(a.sheet, {})
	expect(f.ui.styled(a.frame, "Size")):toEqual(f.types.UDim2.fromOffset(200, 100))
	edge.Parent = b.sheet
	f.settle()
	local otherBefore = f.env.layoutStamp(b.frame)
	before = f.env.layoutStamp(a.frame)
	base:SetAttribute("Token", 35)
	expect(f.env.layoutStamp(a.frame)):toBe(before)
	expect(f.env.layoutStamp(b.frame) > otherBefore):toBe(true)
	edge:Destroy()
	f.settle()
	before = f.env.layoutStamp(a.frame)
	base:SetAttribute("Token", 40)
	expect(f.env.layoutStamp(a.frame)):toBe(before)
	expect(f.reads[b.frame] or 0):toBe(0)
end)

return nil
