--!strict

local Test = require "./harness"
local Brief = require "./brief"
local W = require "./lib/input-world"
local Environment = require "../src/roblox/environment"
local Values = require "../src/roblox/ui-values"
local Kit = require "./lib/measured-fixture"
type World = Kit.World
type Instance = Kit.Instance
local world, controls, reach, composite = Kit.world, Kit.controls, Kit.reach, Kit.composite
local it, expect, throws = Test.it, Test.expect, Brief.throws
local PR = { "Pressed", "Released" }

it("delivers keys without scanning, tracks MousePosition and shares the MouseButton1 InputObject", function(own)
	local w = world(own)
	local _, events = w.action "E"
	local game, scans = w.engine.game, 0
	local desc = game.GetDescendants
	own(w.env.fakeOn(game, "GetDescendants", function()
		scans += 1
		return desc(game)
	end))
	w.keys "E"
	expect({ events, scans }):toEqual { PR, 0 }

	local btn, v2 = w.placed("TextButton", 100, 100, 100, 50), w.lib.Vector2.new
	local pointer = w.action("MousePosition", "ViewportPosition")
	w.hover(400, 300)
	local loc = w.m(w.service, "GetMouseLocation")
	assert(loc == v2(400, 300) and w.state(pointer) == loc)
	local s = w.mouseAt(btn)
	w.ptr(s.X, s.Y, true)
	expect(w.state(pointer)):toEqual(v2(s.X, s.Y))
	w.hover(500, 420)
	expect(w.state(pointer)):toEqual(v2(500, 420))
	w.ptr(500, 420, false)

	local objs: { Instance } = {}
	w.env.event(w.service, "InputBegan"):Connect(function(v)
		local o = Environment.assertInstance(v)
		if o.UserInputType == w.lib.Enum.UserInputType.MouseButton1 then
			table.insert(objs, o)
		end
	end)
	w.click { X = 300, Y = 400 }
	expect(objs[1].UserInputState):toBe(w.lib.Enum.UserInputState.End)
	w.ptr(320, 410, true)
	assert(rawequal(objs[1], objs[2]) and objs[1].UserInputState == w.lib.Enum.UserInputState.Begin)
	w.ptr(500, 300, false)
	local off = w.inset()
	assert(objs[1].UserInputState == w.lib.Enum.UserInputState.End)
	expect(objs[1].Position):toEqual(w.lib.Vector3.new(500 - off.X, 300 - off.Y, 0))
end)

it("routes left/right mouse buttons and preserves origin decision on cross-target release", function(own)
	local w = world(own)
	local items, at = controls(w, w.mouseAt)
	local _, left = w.action "MouseLeftButton"
	local _, right = w.action "MouseRightButton"
	expect(reach(w, at, left, "left")):toEqual { "Frame", "Label", "ScrollerEmpty", "Inner", "World" }

	local m2, proc: { boolean } = w.lib.Enum.UserInputType.MouseButton2, {}
	local log = W.log(
		w.env,
		items.Button,
		{ "MouseButton2Down", "MouseButton2Click", "MouseButton2Up", "InputBegan", "InputEnded", "Activated" },
		function(_, n, v)
			return if (n == "InputBegan" or n == "InputEnded")
					and Environment.assertInstance(v).UserInputType ~= m2
				then nil
				else n
		end
	)
	for _, n in { "InputBegan", "InputEnded" } do
		w.env.event(w.service, n):Connect(function(v, gp)
			if Environment.assertInstance(v).UserInputType == m2 then
				table.insert(proc, gp == true)
			end
		end)
	end
	w.click(at.Button, "right")
	expect({ log, right }):toEqual {
		{ "MouseButton2Down", "InputBegan", "MouseButton2Click", "MouseButton2Up", "InputEnded" },
		{},
	}
	w.click(at.World, "right")
	expect({ right, proc }):toEqual { PR, { true, true, false, false } }
	for _, n in { "ActiveFrame", "Box", "Frame" } do
		throws("unsupported_simulated_input", w.ptr, at[n].X, at[n].Y, true, "right")
	end

	local w2 = world(own)
	local btn = w2.placed("TextButton", 100, 100, 100, 50)
	local act, _, log2 = W.count(w2.env, btn, "Activated"), w2.action "MouseLeftButton"
	local ov = w2.mouseAt(btn)
	w2.ptr(400, 450, true)
	w2.ptr(ov.X, ov.Y, false)
	assert(act() == 0)
	expect(log2):toEqual(PR)
	w2.ptr(ov.X, ov.Y, true)
	w2.ptr(400, 450, false)
	expect(log2):toEqual(PR)
end)

it(
	"ignores inputs held when their context or action becomes enabled across mouse, touch, keyboard and gamepad",
	function(own)
		local function held(
			w: World,
			code: string,
			drive: (boolean) -> (),
			stepAfter: boolean?
		): (Instance, W.Log, Instance)
			local act, log, ctx = w.action(code, "Bool", { Enabled = false })
			drive(true)
			ctx.Enabled = true
			if stepAfter then
				w.step()
				assert(w.state(act) == false)
			end
			drive(false)
			assert(#log == 0 and w.state(act) == false)
			drive(true)
			drive(false)
			expect(log):toEqual(PR)
			return act, log, ctx
		end
		local w = world(own)
		held(w, "MouseLeftButton", function(d)
			w.ptr(400, 450, d)
		end)
		local kAct, kLog, kCtx = held(w, "E", function(d)
			w.key("E", d)
		end, true)
		w.keys "E+"
		kCtx.Enabled = false
		expect(kLog):toEqual { "Pressed", "Released", "Pressed", "Released" }
		w.keys "E-"
		kCtx.Enabled, kAct.Enabled = true, false
		w.keys "E+"
		kAct.Enabled = true
		w.keys "E-"
		assert(w.state(kAct) == false and #kLog == 4)
		w.keys "E"
		expect(#kLog):toBe(6)
		local t, g = world(own, { touch = true }), world(own, { controller = true })
		held(t, "TouchPosition", function(d)
			t.ptr(300, 400, d)
		end)
		held(g, "ButtonX", function(d)
			g.key("Eight", d)
		end)
	end
)

it("routes MouseWheel to Direction1D actions as per-frame rate and sets gameProcessed on Active GUI", function(own)
	local w = world(own)
	local items, at = controls(w, w.mouseAt)
	local zoom, flag, flagLog = w.action("MouseWheel", "Direction1D"), w.action "MouseWheel"
	local proc: { boolean } = {}
	w.env.event(w.service, "InputChanged"):Connect(function(v, gp)
		if Environment.assertInstance(v).UserInputType == w.lib.Enum.UserInputType.MouseWheel then
			table.insert(proc, gp == true)
		end
	end)
	local function spin(pt: W.Point, dir: number, want: number)
		w.wheel(pt, dir)
		if want == 1 then
			expect(w.state(zoom)):toBe(0)
		end
		w.step()
		assert(math.abs(Values.number(w.state(zoom)) / 60 - want) < 1e-9)
		if want ~= 0 then
			w.step()
			expect(w.state(zoom)):toBe(0)
		end
	end
	spin({ X = 400, Y = 450 }, 1, 1)
	for _, n in { "Button", "ScrollerEmpty", "ActiveFrame" } do
		spin(at[n], 1, 0)
	end
	for _, n in { "Frame", "Label" } do
		spin(at[n], -1, -1)
	end
	assert(#flagLog == 0 and w.state(flag) == false and items.Scroller ~= nil)
	expect({ proc[1], proc[5], proc[4] }):toEqual { false, false, true }
end)

it("gates Escape and Tab by CoreGui, respects priority/sink/modifiers and handles Tab release", function(own)
	local w = world(own)
	local _, esc = w.action "Escape"
	local _, tab = w.action "Tab"
	local began = W.count(w.env, w.service, "InputBegan")
	w.keys("Escape", "Tab")
	assert(#esc == 0 and #tab == 0 and began() == 2)
	local starter, player = w.engine.service "StarterGui", w.lib.Enum.CoreGuiType.PlayerList
	w.m(starter, "SetCoreGuiEnabled", player, false)
	expect(w.m(starter, "GetCoreGuiEnabled", player)):toBe(false)
	w.keys("Tab", "Escape")
	expect({ tab, esc }):toEqual { PR, {} }
	w.keys "Tab+"
	w.m(starter, "SetCoreGuiEnabled", player, true)
	w.keys("Tab-", "Tab")
	expect(tab):toEqual { "Pressed", "Released", "Pressed", "Released" }

	local _, a = w.action("K", "Bool", { Priority = 10 })
	local _, b = w.action("K", "Bool", { Priority = 10, Sink = true })
	local _, c = w.action("K", "Bool", { Priority = 5 })
	w.keys "K"
	expect({ a, b, c }):toEqual { PR, PR, {} }
	local _, plain, ctx = w.action("J", "Bool", { Priority = 1 })
	local _, mod = w.action("J", "Bool", nil, { PrimaryModifier = w.lib.Enum.KeyCode.LeftShift }, ctx)
	w.keys("LeftShift+", "J", "LeftShift-")
	expect({ plain, mod }):toEqual { PR, PR }
	w.keys "J"
	expect({ plain, mod }):toEqual { { "Pressed", "Released", "Pressed", "Released" }, PR }
end)

it(
	"blocks new keys while TextBox is focused while releasing earlier holds on plain and composite actions",
	function(own)
		local w = world(own)
		local field = w.placed("TextBox", 100, 100, 200, 40, { ClearTextOnFocus = false })
		local _, held = w.action "E"
		local _, typed = w.action "F"
		local move, zero, up = composite(w), w.lib.Vector2.new(0, 0), w.lib.Vector2.new(0, 1)
		w.keys("E+", "W+")
		expect({ held, w.state(move) }):toEqual { { "Pressed" }, up }
		w.m(field, "CaptureFocus")
		w.step(30)
		expect(w.state(move)):toEqual(up)
		w.keys("F", "D+")
		expect(w.state(move)):toEqual(up)
		w.keys("E-", "W-")
		expect({ typed, held, w.state(move) }):toEqual { {}, PR, zero }
		w.m(field, "ReleaseFocus", false)
		w.step()
		w.keys "W+"
		expect(w.state(move)):toEqual(up)
		w.keys("W-", "D-")
		expect(w.state(move)):toEqual(zero)
	end
)

return nil
