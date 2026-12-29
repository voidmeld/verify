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
local it, expect, constant, throws = Test.it, Test.expect, Brief.constant, Brief.throws
local PR = { "Pressed", "Released" }

it("consumes keyboard navigation while a control is selected while releasing prior holds", function(own)
	local w = world(own)
	local left = w.placed("TextButton", 100, 100, 100, 50, { Name = "Left", Selectable = true })
	local right = w.placed("TextButton", 300, 100, 100, 50, { Name = "Right", Selectable = true })
	local logs: { [string]: W.Log } = {}
	for _, c in { "Up", "Down", "Left", "Right", "Return", "Q", "W", "A", "S", "D" } do
		local _, log = w.action(c)
		logs[c] = log
	end
	local move = composite(w)
	w.step()
	w.gui.SelectedObject = left
	for _, c in { "Up", "Down", "Left", "Right", "Return", "Q" } do
		w.keys(c)
		expect(logs[c]):toEqual(if c == "Q" then PR else {})
	end
	w.gui.SelectedObject = left
	w.keys "D"
	expect(w.gui.SelectedObject):toBe(right)
	w.keys "A"
	expect(w.gui.SelectedObject):toBe(left)
	w.keys("W", "S")
	expect({ logs.W, logs.A, logs.S, logs.D, w.state(move) }):toEqual { {}, {}, {}, {}, w.lib.Vector2.new(0, 0) }
	w.gui.SelectedObject = nil
	w.keys "D"
	expect(logs.D):toEqual(PR)

	local w2 = world(own)
	local btn = w2.placed("TextButton", 100, 100, 100, 50)
	local arrow, aLog = w2.action "Up"
	local letter, lLog = w2.action "W"
	local move2 = composite(w2)
	w2.keys("Up+", "W+")
	w2.gui.SelectedObject = btn
	w2.step(30)
	assert(w2.state(arrow) == true and w2.state(move2) == w2.lib.Vector2.new(0, 1))
	w2.keys("Up-", "W-")
	expect({ aLog, lLog }):toEqual { PR, PR }
	assert(w2.state(letter) == false and w2.state(move2) == w2.lib.Vector2.new(0, 0))
end)

it("routes gamepad navigation, ButtonR2 activation, stick consumption and prior holds", function(own)
	local w = world(own, { controller = true })
	local btn, acts: { unknown } = w.placed("TextButton", 100, 100, 100, 50), {}
	w.env.event(btn, "Activated"):Connect(function(v)
		table.insert(acts, Environment.assertInstance(v).UserInputType)
	end)
	local map = {
		{ "ButtonA", "Nine" },
		{ "ButtonR2", "P" },
		{ "DPadDown", "Three" },
		{ "ButtonB", "Zero" },
		{ "ButtonX", "Eight" },
		{ "ButtonY", "Seven" },
		{ "ButtonL1", "R" },
		{ "ButtonR1", "O" },
		{ "ButtonL2", "E" },
	}
	local logs: { [string]: W.Log }, arrived: W.Log = {}, {}
	for _, p in map do
		local _, log = w.action(p[1])
		logs[p[1]] = log
	end
	w.gui.SelectedObject = btn
	for _, p in map do
		w.keys(p[2])
		if #logs[p[1]] > 0 then
			expect(logs[p[1]]):toEqual(PR)
			table.insert(arrived, p[1])
		end
	end
	expect({ arrived, acts }):toEqual {
		{ "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2" },
		{ w.lib.Enum.UserInputType.Gamepad1, w.lib.Enum.UserInputType.MouseButton1 },
	}
	local stick, v2 = w.action("Thumbstick1", "Direction2D"), w.lib.Vector2.new
	w.keys "W+"
	expect(w.state(stick)):toEqual(v2(0, 0))
	w.keys "W-"
	w.gui.SelectedObject = nil
	w.keys "W+"
	expect(w.state(stick)):toEqual(v2(0, 1))
	w.keys "W-"

	local w2 = world(own, { controller = true })
	local b2 = w2.placed("TextButton", 100, 100, 100, 50)
	local act2, heldLogs: { W.Log } = W.count(w2.env, b2, "Activated"), {}
	local held = { { "ButtonA", "Nine" }, { "ButtonR2", "P" }, { "DPadDown", "Three" } }
	for i, p in held do
		local _, log = w2.action(p[1])
		heldLogs[i] = log
		w2.key(p[2], true)
	end
	w2.gui.SelectedObject = b2
	for i, p in held do
		expect(heldLogs[i]):toEqual { "Pressed" }
		w2.key(p[2], false)
		expect(heldLogs[i]):toEqual(PR)
	end
	expect(act2()):toBe(0)

	local w3 = world(own, { controller = true })
	local f1 = w3.placed("TextButton", 100, 100, 100, 50, { Name = "First" })
	local f2 = w3.placed("TextButton", 300, 100, 100, 50, { Name = "Second" })
	local r2Log = W.log(
		w3.env,
		{ f1, f2 },
		{ "InputBegan", "MouseButton1Click", "Activated", "InputEnded" },
		function(t, n, v, c)
			if n == "Activated" then
				return `{t.Name}.Activated {Environment.assertInstance(v).UserInputType} {c}`
			end
			return if n == "MouseButton1Click"
					or Environment.assertInstance(v).UserInputType == w3.lib.Enum.UserInputType.MouseButton1
				then `{t.Name}.{n}`
				else nil
		end
	)
	w3.gui.SelectedObject = f1
	w3.keys "P+"
	expect(r2Log):toEqual { "First.InputBegan" }
	w3.keys "P-"
	expect(r2Log):toEqual {
		"First.InputBegan",
		"First.MouseButton1Click",
		"First.Activated Enum.UserInputType.MouseButton1 0",
		"First.InputEnded",
	}
	table.clear(r2Log)
	w3.keys "P+"
	w3.gui.SelectedObject = f2
	w3.keys "P-"
	expect(r2Log):toEqual { "First.InputBegan", "First.InputEnded" }
end)

it("handles touch pixels, delta, GUI filtering, pinch, movement and InputObject poke signals", function(own)
	local w = world(own, { touch = true })
	local v2, v3 = w.lib.Vector2.new, w.lib.Vector3.new
	local pos, contact, cLog = w.action("TouchPosition", "ViewportPosition"), w.action "TouchPosition"
	local delta, mouse = w.action("TouchDelta", "Direction2D"), w.action("MousePosition", "ViewportPosition")
	local _, mBtn = w.action "MouseLeftButton"
	local objs: { Instance } = {}
	w.env.event(w.service, "InputBegan"):Connect(function(v)
		table.insert(objs, Environment.assertInstance(v))
	end)
	local origin = w.minimum()
	w.ptr(300, 400, true)
	assert(w.state(pos) == v2(300, 400) and w.state(contact) == true)
	expect({ objs[1].Position, cLog }):toEqual { v3(300 + origin.X, 400 + origin.Y, 0), { "Pressed" } }
	w.hover(330, 380)
	expect(w.state(pos)):toEqual(v2(330, 380))
	w.step()
	local rate = Values.vector(w.state(delta))
	assert(math.abs(rate.X - 1800) < 1e-6 and math.abs(rate.Y + 1200) < 1e-6)
	w.step()
	expect(w.state(delta)):toEqual(v2(0, 0))
	w.ptr(330, 380, false)
	assert(w.state(pos) == v2(-1, -1) and w.state(mouse) == v2(0, 0) and #mBtn == 0)
	expect(cLog):toEqual(PR)

	local w2 = world(own, { touch = true })
	local _, gLog = w2.action "TouchPosition"
	local _, at2 = controls(w2, w2.touchAt)
	expect(reach(w2, at2, gLog)):toEqual { "Frame", "Label", "World" }

	local w3 = world(own, { touch = true })
	local p3, _, pLog = w3.action("TouchPosition", "ViewportPosition"), w3.action "TouchPosition"
	local pinch, started = w3.action("TouchPinch", "Direction1D"), W.count(w3.env, w3.service, "TouchStarted")
	w3.ptr(200, 400, true)
	w3.f2(300, 400, true)
	assert(started() == 2 and w3.state(p3) == v2(-1, -1))
	expect(pLog):toEqual(PR)
	w3.f2(330, 400, true)
	expect(w3.state(p3)):toEqual(v2(-1, -1))
	w3.step()
	assert(math.abs(Values.number(w3.state(pinch)) - 1800) < 1e-6)
	w3.step()
	expect(w3.state(pinch)):toBe(0)
	w3.f2(330, 400, false)
	assert(w3.state(p3) == v2(200, 400))
	expect(pLog):toEqual { "Pressed", "Released", "Pressed" }
	w3.ptr(200, 400, false)
	expect(pLog):toEqual { "Pressed", "Released", "Pressed", "Released" }
	w3.ptr(200, 400, true)
	w3.f2(300, 400, true)
	throws("unsupported_simulated_input", w3.ptr, 200, 400, false, nil)
	w3.f2(300, 400, false)
	w3.ptr(200, 400, false)

	local w4, touchObj: Instance?, changes: W.Log = world(own, { touch = true }), nil, {}
	w4.env.event(w4.service, "TouchStarted"):Connect(function(v)
		local touch = Environment.assertInstance(v)
		touchObj = touch
		W.log(w4.env, touch, "Changed", function(_, _, p)
			return tostring(p)
		end, changes)
	end)
	local frame = w4.placed("Frame", 100, 100, 100, 50)
	local left, fStart = W.count(w4.env, frame, "InputEnded"), w4.touchAt(frame)
	w4.ptr(fStart.X, fStart.Y, true)
	w4.hover(400, 450)
	assert(left() == 1 and table.find(changes, "Position") ~= nil)
	table.clear(changes)
	w4.hover(420, 460)
	assert(table.find(changes, "Position") ~= nil)
	w4.ptr(420, 460, false)
	expect(assert(touchObj).UserInputState):toBe(w4.lib.Enum.UserInputState.End)

	local w5 = world(own, { touch = true })
	local b5, f5 = w5.placed("TextButton", 100, 100, 100, 50), w5.placed("Frame", 300, 100, 100, 50)
	w5.action("TouchPinch", "Direction1D")
	local s5, o5 = w5.touchAt(b5), w5.touchAt(f5)
	w5.ptr(s5.X, s5.Y, true)
	throws("unsupported_simulated_input", w5.f2, 400, 450, true)
	w5.ptr(s5.X, s5.Y, false)
	w5.ptr(200, 450, true)
	throws("unsupported_simulated_input", w5.f2, o5.X, o5.Y, true)
	w5.action("TouchDelta", "Direction2D")
	throws("unsupported_simulated_input", w5.f2, 400, 450, true)
	w5.ptr(200, 450, false)

	local obj = w.env.createEngineInstance "InputObject"
	own(function()
		w.env.releaseObject(obj)
	end)
	local pChg = W.log(w.env, obj, "Changed", function(_, _, p)
		return tostring(p)
	end)
	local pSig: W.Log = {}
	for _, prop in { "Position", "UserInputState" } do
		obj:GetPropertyChangedSignal(prop):Connect(function()
			table.insert(pSig, prop)
		end)
	end
	w.env.poke(obj, "Position", v3(4, 5, 0))
	w.env.poke(obj, "UserInputState", w.lib.Enum.UserInputState.End)
	expect({ pChg, pSig }):toEqual { { "Position", "UserInputState" }, { "Position", "UserInputState" } }
end)

it("Tab treats a StarterGui without a CoreGui simulation as the PlayerList default", function(own)
	local h = W.bareHost(own, { raise = true, read = false, folder = true })
	local starter = h.engine.service "StarterGui"
	local _, log = W.makeAction(h.env, h.lib, h.gui, "Tab")
	local began = W.count(h.env, h.service, "InputBegan")
	throws("unsupported_method", function()
		W.m(h.env, starter, "GetCoreGuiEnabled", h.lib.Enum.CoreGuiType.PlayerList)
	end)
	h.press "Tab"
	assert(#log == 0 and #h.env.scheduler.failures == 0 and began() == 1)
	own(h.env.fakeOn(starter, "GetCoreGuiEnabled", constant(false)))
	h.input.key { code = "Tab", down = true }
	h.env.step(1 / 60)
	expect(log):toEqual { "Pressed" }
	h.input.key { code = "Tab", down = false }
	h.env.step(1 / 60)
end)

return nil
