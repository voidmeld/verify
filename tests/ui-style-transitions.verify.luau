--!strict

local Test = require "./harness"
local F = require "./lib/ui-fixture"
local it, expect = Test.it, Test.expect
local Environment = require "../src/roblox/environment"
local Transition = require "../src/roblox/ui-style-transition"
local Frames = require "../src/roblox/datatypes/cframe"
local rig, invoke, set, mk, near = F.styleRig, F.invoke, F.setProp, F.mk, F.near
local D, O, U, V, C3, TI, E = F.T, F.O, F.U, F.V, F.C3, F.TI, F.E
local LIN, BT = E.EasingStyle.Linear, "BackgroundTransparency"

local function setT(env: Environment.Environment, r: Environment.Instance, p: string, v: unknown)
	invoke(env, r, "SetPropertyTransition", p, v)
end

local function setDT(env: Environment.Environment, r: Environment.Instance, v: unknown)
	invoke(env, r, "SetDefaultPropertyTransition", v)
end

it("settled style watches skip resolution and still publish final motion and destruction", function(own)
	local env, ui, frame, base = rig(own)
	local fires, reads = 0, 0
	local conn = env.connect(invoke(env, frame, "GetStyledPropertyChangedSignal", BT), function()
		fires += 1
	end)
	ui.step()
	local default = env.defaultPropertyOf
	env.defaultPropertyOf = function(o, p)
		reads += 1
		return default(o, p)
	end
	ui.step()
	ui.step()
	expect(reads):toBe(0)
	set(env, base, BT, 0.5)
	ui.step()
	expect(fires):toBe(1)
	setT(env, base, BT, TI(1, LIN))
	set(env, base, BT, 1)
	ui.step()
	env.step(1)
	ui.step()
	expect(fires):toBe(2)
	frame.Parent = nil
	ui.step()
	frame:Destroy()
	ui.step()
	expect(conn.Connected):toBe(false)
end)

it("hover tags interpolate for 0.2 seconds on virtual frames and return through the base transition", function(own)
	local env, ui, frame, base = rig(own)
	setDT(env, base, TI(0.2, LIN))
	expect(ui.styled(frame, BT)):toBe(0)
	frame:AddTag "Hot"
	expect(ui.styled(frame, BT)):toBe(0)
	for i = 1, 4 do
		env.step(0.05)
		ui.step()
		near(ui.styled(frame, BT), i / 4)
	end
	frame:RemoveTag "Hot"
	env.step(0.1)
	near(ui.styled(frame, BT), 0.5)
	env.step(0.11)
	expect({ ui.styled(frame, BT), frame.BackgroundTransparency }):toEqual { 0, 0 }
end)

it("layout animation queries exclude color and transparency while retaining geometry", function(own)
	local env, ui, frame, base, hot = rig(own)
	setDT(env, base, TI(1, LIN))
	set(env, base, "BackgroundColor3", C3(1, 0, 0))
	set(env, hot, "BackgroundColor3", C3(0, 0, 1))
	ui.styled(frame, "BackgroundColor3")
	ui.styled(frame, BT)
	frame:AddTag "Hot"
	env.step(0.1)
	near(ui.styled(frame, BT), 0.1)
	expect({ ui.styled(frame, "BackgroundColor3"), ui.animating(), ui.animating(true) }):toEqual {
		C3(0.9, 0, 0.1),
		true,
		false,
	}
	set(env, base, "Size", O(100, 40))
	set(env, hot, "Size", O(200, 40))
	frame:RemoveTag "Hot"
	ui.styled(frame, "Size")
	frame:AddTag "Hot"
	expect(ui.animating(true)):toBe(true)
	env.step(0.5)
	expect({ ui.styled(frame, "Size"), ui.animating(true) }):toEqual { O(150, 40), true }
	env.step(0.5)
	expect({ ui.styled(frame, "Size"), ui.animating(true) }):toEqual { O(200, 40), false }
end)

it("decoration transitions keep sampling without requesting layout", function(own)
	local env, ui, frame, _, hot, sheet = rig(own)
	env.defineClass("UIGradient", { super = "Instance", properties = { Rotation = 0 } })
	local grad, rule, motion =
		mk(env, "UIGradient", frame), mk(env, "StyleRule", sheet, { Selector = "UIGradient" }), TI(1, LIN)
	set(env, rule, "Rotation", 0)
	setDT(env, rule, motion)
	set(env, hot, "Rotation", 90)
	ui.styled(grad, "Rotation")
	grad:AddTag "Hot"
	env.step(0.25)
	ui.step()
	near(ui.styled(grad, "Rotation"), 22.5)
	expect({ ui.animating(), ui.animating(true) }):toEqual { true, false }
	local corner = mk(env, "StyleRule", sheet, { Selector = "Frame::UICorner" })
	local hotCorner = mk(env, "StyleRule", sheet, { Selector = ".Hot::UICorner", Priority = 2 })
	set(env, corner, "CornerRadius", U(0, 0))
	setDT(env, corner, motion)
	set(env, hotCorner, "CornerRadius", U(0, 20))
	ui.component(frame, "UICorner", "CornerRadius")
	frame:AddTag "Hot"
	env.step(0.25)
	ui.step()
	expect({ ui.component(frame, "UICorner", "CornerRadius"), ui.animating(), ui.animating(true) }):toEqual {
		U(0, 5),
		true,
		false,
	}
end)

it("retargeting samples the current interpolation even without an intervening read", function(own)
	local env, ui, frame, base, hot = rig(own)
	setDT(env, base, TI(0.2, LIN))
	ui.styled(frame, BT)
	frame:AddTag "Hot"
	env.step(0.1)
	set(env, hot, BT, 0.25)
	near(ui.styled(frame, BT), 0.5)
	env.step(0.1)
	near(ui.styled(frame, BT), 0.375)
	env.step(0.11)
	expect(ui.styled(frame, BT)):toBe(0.25)
end)

it("zero duration overrides the default and takes effect immediately", function(own)
	local env, ui, frame, base, hot = rig(own)
	setDT(env, base, TI(0.2))
	setT(env, hot, BT, TI(0))
	ui.styled(frame, BT)
	frame:AddTag "Hot"
	expect(ui.styled(frame, BT)):toBe(1)
end)

it("delay holds the current value and repeats and reverses are ignored", function(own)
	local env, ui, frame, base = rig(own)
	setDT(env, base, TI(0.2, LIN, E.EasingDirection.Out, -1, true, 0.1))
	ui.styled(frame, BT)
	frame:AddTag "Hot"
	env.step(0.05)
	expect(ui.styled(frame, BT)):toBe(0)
	env.step(0.15)
	near(ui.styled(frame, BT), 0.5)
	env.step(1)
	expect(ui.styled(frame, BT)):toBe(1)
end)

it("transition tokens retarget styled theme values and preserve raw overrides", function(own)
	local env, ui, frame, base, _, sheet = rig(own)
	sheet:SetAttribute("Motion", TI(0.2, LIN))
	sheet:SetAttribute("Alpha", 0)
	set(env, base, BT, "$Alpha")
	setT(env, base, BT, "$Motion")
	ui.styled(frame, BT)
	sheet:SetAttribute("Alpha", 1)
	env.step(0.1)
	near(ui.styled(frame, BT), 0.5)
	frame.BackgroundTransparency = 0.8
	sheet:SetAttribute("Alpha", 0)
	env.step(0.1)
	expect(ui.styled(frame, BT)):toBe(0.8)
	frame:ResetPropertyToDefault(BT)
	near(ui.styled(frame, BT), 0.25)
end)

it("removing rules uses the surviving transition and removing its scope snaps to the default", function(own)
	local env, ui, frame, base, hot, _, link = rig(own)
	setDT(env, base, TI(0.2, LIN))
	frame:AddTag "Hot"
	ui.styled(frame, BT)
	hot:Destroy()
	env.step(0.1)
	near(ui.styled(frame, BT), 0.5)
	link:Destroy()
	expect(ui.styled(frame, BT)):toBe(0)
	ui.close()
	expect(env.liveConnections()):toBe(0)
end)

it("default transition accessors share the star entry and replacement clears it", function(own)
	local env, _, _, base = rig(own)
	local timing = TI(0.2)
	setDT(env, base, timing)
	expect({ invoke(env, base, "GetDefaultPropertyTransition"), invoke(env, base, "GetPropertyTransitions") }):toEqual {
		timing,
		{ ["*"] = timing },
	}
	invoke(env, base, "SetPropertyTransitions", {})
	expect(invoke(env, base, "GetDefaultPropertyTransition")):toBe(nil)
	setT(env, base, "*", timing)
	expect(invoke(env, base, "GetDefaultPropertyTransition")):toBe(timing)
end)

it("all easing styles and directions map to reference sample points", function()
	local samples: { [string]: number } = {
		Linear = 0.25,
		Sine = 0.0761204675,
		Quad = 0.0625,
		Cubic = 0.015625,
		Quart = 0.00390625,
		Quint = 0.0009765625,
		Exponential = 0.00552427173,
		Circular = 0.0317541634,
		Back = -0.0641365625,
		Bounce = 0.02734375,
		Elastic = -0.00552427173,
	}
	for style, exp in pairs(samples) do
		near(Transition.ease(0.25, style, "In"), exp)
		near(Transition.ease(0.75, style, "Out"), 1 - exp)
		for _, dir in { "In", "Out", "InOut" } do
			expect({ Transition.ease(0, style, dir), Transition.ease(1, style, dir) }):toEqual { 0, 1 }
		end
		near(Transition.ease(0.5, style, "InOut"), 0.5)
	end
	near(Transition.ease(0.25, "Quad", "InOut"), 0.125)
	near(Transition.ease(0.25, "Back", "InOut"), -0.09968184375)
	near(Transition.ease(0.25, "Elastic", "InOut"), 0.0119694444)
end)

it("styled properties interpolate every tweenable datatype and switch discrete values", function(own)
	local cases: { { unknown } } = {
		{ 0, 8, 4 },
		{ C3(), C3(1, 0.5, 0.25), C3(0.5, 0.25, 0.125) },
		{ U(0, 0), U(1, 20), U(0.5, 10) },
		{ D.UDim2.new(), D.UDim2.new(1, 20, 0.5, 40), D.UDim2.new(0.5, 10, 0.25, 20) },
		{ V(), V(8, 4), V(4, 2) },
		{ D.Vector2int16.new(), D.Vector2int16.new(8, 4), D.Vector2int16.new(4, 2) },
		{ D.Vector3.new(), D.Vector3.new(8, 4, 2), D.Vector3.new(4, 2, 1) },
		{ D.Rect.new(), D.Rect.new(2, 4, 8, 12), D.Rect.new(1, 2, 4, 6) },
		{ D.CFrame.new(), D.CFrame.new(8, 4, 2), D.CFrame.new(4, 2, 1) },
		{ false, true, true },
		{ E.AutomaticSize.None, E.AutomaticSize.X, E.AutomaticSize.X },
		{ "before", "after", "after" },
	}
	for i, row in cases do
		local env, ui, frame, base = rig(own)
		local timing, prop = TI(0.2, LIN), "Value" .. i
		setDT(env, base, timing)
		env.defineClass("Styled" .. i, { super = "Frame", properties = { [prop] = row[1] } })
		local obj = mk(env, "Styled" .. i, frame)
		set(env, base, prop, row[1])
		expect(ui.styled(obj, prop)):toBe(row[1])
		set(env, base, prop, row[2])
		env.step(timing.Time / 2)
		expect(ui.styled(obj, prop)):toEqual(row[3])
		env.step(0.11)
		expect(ui.styled(obj, prop)):toEqual(row[2])
	end
end)

it("CFrame transitions interpolate rotation on the place scheduler clock", function(own)
	local env, ui, frame, base = rig(own)
	env.defineClass("StyledTransform", { super = "Frame", properties = { Transform = D.CFrame.new() } })
	local obj = mk(env, "StyledTransform", frame)
	setDT(env, base, TI(0.2, LIN))
	ui.styled(obj, "Transform")
	set(env, base, "Transform", D.CFrame.Angles(0, math.pi / 2, 0))
	env.scheduler.advance(0.1)
	ui.step()
	local _, y = Frames.expect(ui.styled(obj, "Transform"), 1):ToOrientation()
	near(y, math.pi / 4)
end)

it("retargeting during delay holds the current value and restarts the delay", function(own)
	local env, ui, frame, base, hot = rig(own)
	setDT(env, base, TI(0.2, LIN, E.EasingDirection.Out, 0, false, 0.1))
	ui.styled(frame, BT)
	frame:AddTag "Hot"
	env.step(0.05)
	set(env, hot, BT, 0.5)
	env.step(0.075)
	expect(ui.styled(frame, BT)):toBe(0)
	env.step(0.125)
	near(ui.styled(frame, BT), 0.25)
end)

it("invalid and unresolved transition tokens retain precise refusals", function(own)
	local env, ui, frame, base, _, sheet = rig(own)
	sheet:SetAttribute("Invalid", 1)
	for _, entry in { { "$Missing", "missing token Missing" }, { "$Invalid", "transition requires TweenInfo" } } do
		setDT(env, base, entry[1])
		local ok, detail = pcall(ui.styled, frame, BT)
		expect({ ok, string.find(tostring(detail), entry[2], 1, true) ~= nil }):toEqual { false, true }
	end
end)

it("ancestor tag and parent changes retarget descendant transitions", function(own)
	local env, ui, frame, base, _, sheet = rig(own)
	setDT(env, base, TI(0.2, LIN))
	local lit = mk(env, "StyleRule", sheet, { Selector = ".Lit > Frame", Priority = 3 })
	set(env, lit, BT, 1)
	local child, other = mk(env, "Frame", frame), mk(env, "Frame", frame.Parent)
	expect({ ui.styled(child, BT), ui.styled(frame, BT) }):toEqual { 0, 0 }
	frame:AddTag "Lit"
	other:AddTag "Unrelated"
	env.step(0.1)
	near(ui.styled(child, BT), 0.5)
	expect(ui.styled(frame, BT)):toBe(0)
	env.step(0.11)
	expect(ui.styled(child, BT)):toBe(1)
	child.Parent = other
	env.step(0.1)
	near(ui.styled(child, BT), 0.5)
	env.step(0.11)
	expect(ui.styled(child, BT)):toBe(0)
end)

it("a tag retarget preserves an unread token transition", function(own)
	local env, ui, frame, base, _, sheet = rig(own)
	sheet:SetAttribute("Alpha", 0)
	set(env, base, BT, "$Alpha")
	setDT(env, base, TI(0.2, LIN))
	ui.styled(frame, BT)
	sheet:SetAttribute("Alpha", 0.5)
	env.step(0.1)
	frame:AddTag "Hot"
	near(ui.styled(frame, BT), 0.25)
	env.step(0.1)
	near(ui.styled(frame, BT), 0.625)
end)

return nil
