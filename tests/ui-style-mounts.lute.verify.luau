--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Roblox = require "../src/roblox"
local Transition = require "../src/roblox/ui-style-transition"
local Kit = require "./lib/style-fixture"
local fixture = Kit.fixture

local function measurements(reads: { [Roblox.Instance]: number }): number
	local total = 0
	for _, count in reads do
		total += count
	end
	return total
end

it("rule and sheet disposal releases indexes and preserves independent scopes", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	f.settle()
	a.rule:Destroy()
	f.lays(a.frame, 0, 0)
	expect(f.reads[b.frame] or 0):toBe(0)
	b.sheet:Destroy()
	f.lays(b.frame, 0, 0)
	a.root:Destroy()
	table.remove(f.roots, 1)
	f.settle()
	f.close()
	expect(f.env.liveConnections()):toBe(0)
end)

it("repeated independent mounts and edits require bounded measurements", function(own)
	local f = fixture(own)
	local total = 0
	for _ = 1, 9 do
		local mounted = f.mount()
		f.layout.step()
		f.layout.step()
		local measured = measurements(f.reads)
		expect(measured):toBe(1)
		total += measured
		table.clear(f.reads)
		f.resize(mounted.rule, 240, 120)
		f.layout.step()
		expect(measurements(f.reads)):toBe(1)
		f.sized(mounted.frame, 240, 120)
		table.clear(f.reads)
	end
	expect(total):toBe(9)
	local epoch = f.env.layoutEpoch()
	f.env.invalidateLayout()
	f.layout.step()
	expect(measurements(f.reads)):toBe(9)
	expect(f.env.layoutEpoch() > epoch):toBe(true)
end)

it("live mount validation and style notifications visit only changed trees", function(own)
	local f = fixture(own, true)
	local mounts = {}
	local expectedReads: number? = nil
	local function untouched()
		for _, previous in mounts do
			assert((f.layoutReads[previous.frame] or 0) == 0, `old layout reads {f.layoutReads[previous.frame]}`)
			assert((f.styleVisits[previous.frame] or 0) == 0, `old style visits {f.styleVisits[previous.frame]}`)
		end
	end
	for _ = 1, 24 do
		f.settle()
		local mounted = f.mount()
		local styledFires, propertyFires = 0, 0
		mounted.frame.StyledPropertiesChanged:Connect(function()
			styledFires += 1
		end)
		f.env.connect(f.env.method(mounted.frame, "GetStyledPropertyChangedSignal")(mounted.frame, "Size"), function()
			propertyFires += 1
		end)
		f.ui.styled(mounted.frame, "Size")
		f.layout.step()
		local count = f.layoutReads[mounted.frame] or 0
		expect(count > 0):toBe(true)
		expectedReads = expectedReads or count
		expect(count):toBe(expectedReads)
		untouched()
		f.settle()
		f.resize(mounted.rule, 250, 125)
		table.clear(f.styleVisits)
		f.lays(mounted.frame, 250, 125)
		expect(styledFires):toBe(1)
		expect(propertyFires):toBe(1)
		untouched()
		table.insert(mounts, mounted)
	end
end)

it("geometry reads flush their own roots and leave independent dirty roots pending", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	f.settle()
	f.resize(a.rule, 240, 120)
	f.resize(b.rule, 360, 180)
	f.sized(a.frame, 240, 120)
	expect(f.layoutReads[b.frame] or 0):toBe(0)
	expect(f.env.propertyOf(b.frame, "AbsoluteSize")):toEqual(f.types.Vector2.new(200, 100))
	f.sized(b.frame, 360, 180)
	f.settle()
	local invalid = f.env.createInstance("UITableLayout", { Parent = b.frame })
	f.sized(a.frame, 240, 120)
	expect((pcall(f.layout.step))):toBe(false)
	invalid:Destroy()
	f.resize(b.rule, 400, 200)
	f.sized(b.frame, 400, 200)
end)

it("failed style observations stay dirty until their rules are repaired", function(own)
	local f = fixture(own)
	local mounted = f.mount()
	f.env.method(mounted.frame, "GetStyledPropertyChangedSignal")(mounted.frame, "Size")
	f.settle()
	mounted.rule.Selector = "Frame:hover"
	expect((pcall(f.ui.step))):toBe(false)
	expect((pcall(f.ui.step))):toBe(false)
	mounted.rule.Selector = "Frame"
	f.resize(mounted.rule, 300, 150)
	f.ui.step()
	f.sized(mounted.frame, 300, 150)
end)

it("geometry readers share a flush within each root while other roots stay pending", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	local child = f.env.createInstance("Frame", { Parent = a.root })
	local flushes = 0
	local flush = f.layout.flush
	f.layout.flush = function(object)
		flushes += 1
		flush(object)
	end
	f.sized(a.frame, 200, 100)
	f.sized(child, 200, 100)
	expect(flushes):toBe(1)
	f.sized(b.frame, 200, 100)
	expect(flushes):toBe(2)
	f.resize(a.rule, 300, 150)
	f.sized(child, 300, 150)
	f.sized(a.frame, 300, 150)
	expect(flushes):toBe(3)
	f.env.method(a.rule, "SetPropertyTransition")(
		a.rule,
		"Size",
		f.types.TweenInfo.new(1, f.types.Enum.EasingStyle.Linear)
	)
	f.ui.styled(a.frame, "Size")
	f.ui.styled(child, "Size")
	f.resize(a.rule, 400, 200)
	f.env.step(0.5)
	f.sized(a.frame, 350, 175)
	f.sized(child, 350, 175)
	expect(flushes):toBe(4)
end)

it("settled transition definitions require no per-step motion checks across live mounts", function(own)
	local f = fixture(own, true)
	local last = f.mount()
	for index = 1, 24 do
		local mounted = if index == 1 then last else f.mount()
		f.env.method(mounted.rule, "SetPropertyTransition")(
			mounted.rule,
			"BackgroundTransparency",
			f.types.TweenInfo.new(1, f.types.Enum.EasingStyle.Linear)
		)
		f.ui.styled(mounted.frame, "BackgroundTransparency")
		last = mounted
	end
	f.settle()
	local checks = 0
	local running = Transition.running
	Transition.running = function(motion, now)
		checks += 1
		return running(motion, now)
	end
	own(function()
		Transition.running = running
	end)
	f.layout.step()
	expect(f.ui.animating()):toBe(false)
	expect(f.ui.animating(true)):toBe(false)
	expect(checks):toBe(0)
	f.set(last.rule, "BackgroundTransparency", 1)
	f.env.step(0.5)
	f.ui.step()
	expect(f.ui.styled(last.frame, "BackgroundTransparency")):toBe(0.5)
	expect(f.ui.animating()):toBe(true)
	f.env.step(0.5)
	f.ui.step()
	expect(f.ui.styled(last.frame, "BackgroundTransparency")):toBe(1)
	f.settle()
	checks = 0
	f.layout.step()
	expect(f.ui.animating()):toBe(false)
	expect(checks):toBe(0)
	f.set(last.rule, "BackgroundTransparency", 0)
	f.env.step(0.5)
	f.ui.step()
	expect(f.ui.styled(last.frame, "BackgroundTransparency")):toBe(0.5)
end)

it("unread sheet edits coalesce scope work and reads reopen invalidation", function(own)
	local f = fixture(own)
	local a, b = f.mount(), f.mount()
	f.settle()
	local stamps = 0
	local stamp = f.env.stampLayout
	f.env.stampLayout = function(object)
		stamps += 1
		stamp(object)
	end
	f.resize(a.rule, 201, 101)
	local first = stamps
	expect(first > 0):toBe(true)
	for index = 2, 100 do
		f.resize(a.rule, 200 + index, 100 + index)
	end
	expect(stamps):toBe(first)
	f.sized(a.frame, 300, 200)
	expect(f.layoutReads[b.frame] or 0):toBe(0)
	f.resize(a.rule, 400, 250)
	expect(stamps > first):toBe(true)
	expect(f.ui.styled(a.frame, "Size")):toEqual(f.types.UDim2.fromOffset(400, 250))
	local afterRead = stamps
	f.resize(a.rule, 500, 300)
	expect(stamps > afterRead):toBe(true)
	f.sized(a.frame, 500, 300)
end)

it("lays out a styled tree whose folder holds padding without reading folder geometry", function(own)
	local f = fixture(own)
	local a = f.mount()
	local folder = f.env.createInstance("Folder", { Name = "StateTags", Parent = a.frame })
	f.env.createInstance("UIPadding", { Parent = folder, PaddingLeft = f.types.UDim.new(0, 12) })
	local child = f.env.createInstance("Frame", { Parent = a.frame })
	f.lays(a.frame, 200, 100)
	expect(child.AbsolutePosition):toEqual(a.frame.AbsolutePosition)
end)

return nil
