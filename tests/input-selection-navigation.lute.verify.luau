--!strict

local Test = require "./harness"
local UF = require "./lib/ui-fixture"
local W = require "./lib/input-world"
local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local Gamepad = require "../src/roblox/input-gamepad"
local Vector = require "../src/roblox/datatypes/vector"

local it, expect = Test.it, Test.expect
local textSelectionProbe = [=[
local pad, s, b = false, Instance.new("ScreenGui"), Instance.new("TextBox"); s.Parent = game.Players.LocalPlayer.PlayerGui
b.Text, b.ClearTextOnFocus, b.TextEditable, b.Size, b.Parent = "seed", false, false, UDim2.fromOffset(200, 40), s
local v, g, f, r = game.UserInputService:CreateVirtualInput(), game.GuiService, 0, 0
b.Focused:Connect(function() f += 1 end); b.FocusLost:Connect(function(sub, c) r += 1; if not pad then assert(sub and c.KeyCode == Enum.KeyCode.Return, "submit carries its input") end end)
local function p() local c = if pad then Enum.KeyCode.Nine else Enum.KeyCode.Return; v:SendKey(true, c, false); task.wait(0.05); v:SendKey(false, c, false); task.wait(0.05) end
task.wait(0.05); g.SelectedObject = b; p(); assert(not b:IsFocused() and f == 0, "noneditable selection does not enter editing"); b.TextEditable = true; p()
assert(b:IsFocused() and f == 1 and r == 0, "accept enters editing once without submitting"); assert(b.Text == "seed", "selection entry retains text when ClearTextOnFocus is false")
if pad then b:ReleaseFocus() else p() end; assert(not b:IsFocused() and r == 1, "the edit releases once"); g.SelectedObject = nil; s:Destroy(); return true
]=]
local padTextSelectionProbe = string.gsub(textSelectionProbe, "= false", "= true", 1)

it("selection publication preserves authored layout changes in selection handlers", function(own)
	local h = W.bareHost(own, { controller = true, resetPad = true })
	local u2, v2, env, sel = h.lib.UDim2.fromOffset, h.lib.Vector2.new, h.env, h.selection
	local screen = env.createInstance("ScreenGui", { Parent = h.gui, IgnoreGuiInset = true })
	local first = env.createInstance("TextButton", { Parent = screen, Text = "", Size = u2(30, 30) })
	local second = assert(first:Clone())
	second.Position, second.Parent = u2(50, 0), screen
	W.m(env, h.service, "GetGamepadState", h.lib.Enum.UserInputType.Gamepad1)
	env.poke(sel, "SelectedObject", first)
	h.layout.step()
	local events, move = 0, false
	local changed = sel:GetPropertyChangedSignal("SelectedObject"):Connect(function()
		events += 1
		if move then
			second.Position = u2(80, 0)
		end
	end)
	own(function()
		changed:Disconnect()
	end)
	local before = env.revision()
	h.press("Four", true)
	expect({ env.revision(), env.propertyOf(sel, "SelectedObject"), events }):toEqual { before, second, 1 }
	move = true
	h.press("Two", true)
	expect({ env.revision() > before, second.AbsolutePosition, events }):toEqual { true, v2(80, 0), 2 }
	move = false
	local cur = env.revision()
	sel.SelectedObject = second
	h.layout.step()
	expect({ env.revision(), events }):toEqual { cur, 3 }
	local sc = env.createInstance("ScrollingFrame", {
		Parent = screen,
		Size = u2(100, 100),
		CanvasSize = u2(100, 400),
		ScrollingDirection = h.lib.Enum.ScrollingDirection.Y,
	})
	second.Parent, second.Position, first.NextSelectionRight = sc, u2(0, 300), second
	env.poke(sel, "SelectedObject", first)
	h.layout.step()
	h.press("Four", true)
	local obs = Vector.expect2(sc.CanvasPosition, 1)
	expect({ env.propertyOf(sel, "SelectedObject"), obs.Y > 0, second.AbsolutePosition }):toEqual {
		second,
		true,
		v2(0, 300 - obs.Y),
	}
end)

it("a hot-plugged virtual controller connects, takes primacy on pad input and disconnects", function(own)
	local h = W.bareHost(own, { resetPad = true })
	local env, s, pref, pad1, v2 =
		h.env, h.service, h.lib.Enum.PreferredInput, h.lib.Enum.UserInputType.Gamepad1, h.lib.Vector2.new
	local axis = W.makeAction(env, h.lib, h.gui, "Thumbstick2", "Direction2D", { Priority = 10, Sink = true })
	local axes: { unknown } = {}
	env.event(axis, "StateChanged"):Connect(function(v)
		table.insert(axes, v)
	end)
	local changes = W.log(env, s, "LastInputTypeChanged", function(_, _, k)
		return tostring(k)
	end)
	local devs = W.log(env, s, { "GamepadConnected", "GamepadDisconnected" }, function(_, n, g)
		return (if n == "GamepadConnected" then "connected " else "disconnected ") .. tostring(g)
	end)
	local kinds = W.log(env, s, "InputBegan", function(_, _, o)
		return tostring(env.propertyOf(Roblox.assertInstance(o), "UserInputType"))
	end)
	h.press "Nine"
	expect(kinds):toEqual { "Enum.UserInputType.Keyboard" }
	h.input.connectGamepad()
	expect({
		devs,
		s.GamepadEnabled,
		W.m(env, s, "GetConnectedGamepads"),
		s.PreferredInput,
		(pcall(h.input.connectGamepad)),
	}):toEqual {
		{ "connected Enum.UserInputType.Gamepad1" },
		true,
		{ pad1 },
		pref.KeyboardAndMouse,
		false,
	}
	h.press "Nine"
	expect({ kinds[2], s.PreferredInput }):toEqual { "Enum.UserInputType.Gamepad1", pref.Gamepad }
	for _, down in { true, false } do
		h.input.key { code = "I", down = down }
		env.step(1 / 60)
		expect(W.m(env, axis, "GetState")):toEqual(if down then v2(0, 1) else h.lib.Vector2.zero)
	end
	expect(axes):toEqual { v2(0, 1), h.lib.Vector2.zero }
	h.input.disconnectGamepad()
	expect({ devs[2], s.GamepadEnabled, s.PreferredInput, (pcall(h.input.disconnectGamepad)) }):toEqual {
		"disconnected Enum.UserInputType.Gamepad1",
		false,
		pref.KeyboardAndMouse,
		false,
	}
	h.press "Nine"
	expect({ kinds[3], changes }):toEqual {
		"Enum.UserInputType.Keyboard",
		{ "Enum.UserInputType.Keyboard", "Enum.UserInputType.Gamepad1", "Enum.UserInputType.Keyboard" },
	}
	for _, down in { true, false } do
		h.input.pointer { x = 10, y = 10, button = "left", down = down }
	end
	expect({ changes[4], changes[5], W.m(env, s, "GetLastInputType") }):toEqual {
		"Enum.UserInputType.MouseButton1",
		"Enum.UserInputType.MouseMovement",
		h.lib.Enum.UserInputType.MouseMovement,
	}
end)

it("gamepad state publication keeps authored geometry revisions for callback writes", function(own)
	local bridge, roots = UF.layoutBridge(own)
	local env, lib = bridge.environment, bridge.placeEngine().datatypes
	local screen = env.createInstance "ScreenGui"
	table.insert(roots, screen)
	own(function()
		screen:Destroy()
	end)
	local target, events, move =
		env.createInstance("Frame", { Parent = screen, Size = lib.UDim2.fromOffset(100, 40) }), 0, false
	local gamepad = Gamepad.create(env, lib, function(kind: unknown): Roblox.Instance
		local obj = env.createEngineInstance "InputObject"
		env.poke(obj, "UserInputType", kind)
		env.poke(obj, "Position", lib.Vector3.zero)
		own(function()
			env.releaseObject(obj)
		end)
		return obj
	end, function()
		events += 1
		if move then
			target.Position = lib.UDim2.fromOffset(40, 30)
		end
	end)
	gamepad.state(lib.Enum.UserInputType.Gamepad1)
	local layout = assert(bridge.layout)
	layout.step()
	local before, published = env.revision()
	gamepad.key("Eight", true)
	gamepad.key("Eight", false)
	local after, updated = env.revision()
	expect({ after, updated > published, events }):toEqual { before, true, 2 }
	move = true
	gamepad.key("Eight", true)
	expect(env.revision() > after):toBe(true)
	layout.step()
	expect(target.AbsolutePosition):toEqual(lib.Vector2.new(40, 30))
end)

local probeRows: { { unknown } } = {
	{
		"keyboard bindings require both modifiers before the key and release their original actions",
		[=[
local s, n, v = Instance.new("ScreenGui"), { Plain = 0, Chord = 0 }, game.UserInputService:CreateVirtualInput(); s.Parent = game.Players.LocalPlayer.PlayerGui
local function act(k, pr, m1, m2)
	local c, a, b = Instance.new("InputContext"), Instance.new("InputAction"), Instance.new("InputBinding")
	c.Priority, c.Sink, c.Parent, a.Parent, b.KeyCode, b.Parent = pr, true, s, c, Enum.KeyCode.K, a
	if m1 then b.PrimaryModifier = m1 end; if m2 then b.SecondaryModifier = m2 end; a.Pressed:Connect(function() n[k] += 1 end); return a
end
act("Plain", 1); local ch = act("Chord", 2, Enum.KeyCode.LeftShift, Enum.KeyCode.LeftControl)
local function send(c, d) v:SendKey(d, c, false); task.wait(0.05) end; local function tap() send(Enum.KeyCode.K, true); send(Enum.KeyCode.K, false) end
tap(); assert(n.Plain == 1 and n.Chord == 0, "plain key excludes the chord"); send(Enum.KeyCode.LeftShift, true); tap(); assert(n.Plain == 2 and n.Chord == 0, "one modifier does not satisfy two")
send(Enum.KeyCode.LeftControl, true); send(Enum.KeyCode.K, true); assert(n.Plain == 2 and n.Chord == 1, "qualified higher priority chord sinks the plain key")
send(Enum.KeyCode.LeftShift, false); assert(not ch:GetState(), "releasing either required modifier releases the held action")
send(Enum.KeyCode.K, false); assert(not ch:GetState(), "key release resets the chord after its modifier released"); send(Enum.KeyCode.LeftShift, true); tap(); assert(n.Chord == 2, "the chord can activate again")
send(Enum.KeyCode.LeftShift, false); send(Enum.KeyCode.LeftControl, false); send(Enum.KeyCode.K, true); send(Enum.KeyCode.LeftShift, true); send(Enum.KeyCode.LeftControl, true)
assert(n.Plain == 3 and n.Chord == 2, "late modifiers do not steal an existing key"); send(Enum.KeyCode.K, false); send(Enum.KeyCode.LeftShift, false); send(Enum.KeyCode.LeftControl, false); s:Destroy(); return true
]=],
	},
	{ "Return accepts a selected TextBox without submitting the entering key", textSelectionProbe },
	{
		"Return TextBox focus and processed events match Studio 0.745",
		[=[
local s, b = Instance.new("ScreenGui"), Instance.new("TextBox"); s.Parent = game.Players.LocalPlayer.PlayerGui
b.Text, b.ClearTextOnFocus, b.Size, b.Parent = "seed", false, UDim2.fromOffset(200, 40), s
local u, g, ev = game.UserInputService, game.GuiService, {}; local v = u:CreateVirtualInput()
local function rec(e) table.insert(ev, `{e}/{u:GetFocusedTextBox() == b}/{b.CursorPosition}`) end
local cs = { b.Focused:Connect(function() rec("focused") end), b.FocusLost:Connect(function(sub, c) assert(sub and c.KeyCode == Enum.KeyCode.Return); rec("lost") end),
	u.InputBegan:Connect(function(o, p) if o.KeyCode == Enum.KeyCode.Return then rec("began/" .. tostring(p)) end end),
	u.InputEnded:Connect(function(o, p) if o.KeyCode == Enum.KeyCode.Return then rec("ended/" .. tostring(p)) end end) }
task.wait(0.05); g.SelectedObject = b; for _ = 1, 2 do v:SendKey(true, Enum.KeyCode.Return, false); task.wait(0.05); v:SendKey(false, Enum.KeyCode.Return, false); task.wait(0.05) end
assert(table.concat(ev, "|") == "focused/true/5|began/false/true/5|ended/true/true/5|lost/false/-1|began/true/false/-1|ended/false/false/-1" , table.concat(ev, "|")); assert(b.Text == "seed" and g.SelectedObject == b)
for _, c in cs do c:Disconnect() end; g.SelectedObject = nil; s:Destroy(); return true
]=],
	},
	{ "ButtonA accepts a selected editable TextBox", padTextSelectionProbe, true },
	{
		"controller selection routes activation and DPad repeats",
		require "./fixtures/input-controller-selection",
		true,
	},
	{
		"virtual controller events match native button trigger and stick traces",
		require "./fixtures/input-virtual-controller",
		true,
	},
	{
		"arrow keys move GuiService selection and Return activates it as Studio 0.744 does",
		[==[
local RS, UIS, GS = game:GetService("RunService"), game:GetService("UserInputService"), game:GetService("GuiService")
local v, g, log = UIS:CreateVirtualInput(), Instance.new("ScreenGui"), {}; g.Parent = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local function btn(n, x, y) local b = Instance.new("TextButton"); b.Name, b.Size, b.Position, b.Parent = n, UDim2.fromOffset(100, 50), UDim2.fromOffset(x, y), g; b.Activated:Connect(function(i) table.insert(log, `activated:{n}:{i.KeyCode.Name}`) end); return b end
local b1 = btn("B1", 100, 200); btn("B2", 250, 200); btn("B3", 400, 200); btn("Below", 250, 350)
local ctx, act = Instance.new("InputContext"), Instance.new("InputAction"); ctx.Priority, ctx.Parent, act.Parent = 3000, g, ctx
for _, c in { Enum.KeyCode.Right, Enum.KeyCode.Return, Enum.KeyCode.E } do local b = Instance.new("InputBinding"); b.KeyCode, b.Parent = c, act end
act.Pressed:Connect(function() table.insert(log, "action") end); local began = UIS.InputBegan:Connect(function(i, p) table.insert(log, `began:{i.KeyCode.Name}:{p}`) end)
RS.RenderStepped:Wait(); GS.SelectedObject = b1
for _, c in { Enum.KeyCode.Right, Enum.KeyCode.Down, Enum.KeyCode.Return, Enum.KeyCode.E } do
	v:SendKey(true, c, false); RS.RenderStepped:Wait(); v:SendKey(false, c, false); RS.RenderStepped:Wait(); table.insert(log, `|{GS.SelectedObject and GS.SelectedObject.Name or "nil"}`)
end
began:Disconnect(); GS.SelectedObject = nil; g:Destroy(); local got = table.concat(log, " ")
assert(got == "began:Right:true |B2 began:Down:true |Below began:Return:true activated:Below:Return |Below began:E:false action |Below", "got " .. got); return true
]==],
	},
	{
		"Return inserts a hard break at the multiline TextBox cursor",
		[=[
local s, b = Instance.new("ScreenGui"), Instance.new("TextBox"); s.Parent = game.Players.LocalPlayer.PlayerGui
b.Text, b.ClearTextOnFocus, b.MultiLine, b.Size, b.Parent = "éx", false, true, UDim2.fromOffset(200, 100), s; b:CaptureFocus(); b.CursorPosition = 3
local v = game.UserInputService:CreateVirtualInput(); v:SendKey(true, Enum.KeyCode.Return, false); task.wait(0.05); v:SendKey(false, Enum.KeyCode.Return, false); task.wait(0.05)
assert(b:IsFocused(), "multiline Return retains editing focus"); assert(b.Text == "é\nx", "multiline Return inserts at the UTF-8 cursor"); assert(b.CursorPosition == 4, "multiline Return advances the byte cursor"); b:ReleaseFocus(); s:Destroy(); return true
]=],
	},
	{
		"ScreenGui selection groups stop and release navigation",
		[=[
local s, b1 = Instance.new("ScreenGui"), Instance.new("TextButton"); s.IgnoreGuiInset, s.Parent, s.SelectionGroup, s.SelectionBehaviorRight = true, game.Players.LocalPlayer.PlayerGui, true, Enum.SelectionBehavior.Stop
local o = s:Clone(); o.Parent = s.Parent; b1.Text, b1.Size, b1.Position, b1.Parent = "", UDim2.fromOffset(100, 40), UDim2.fromOffset(100, 100), s
local b2 = b1:Clone(); b2.Position, b2.Parent = UDim2.fromOffset(300, 100), o; local v, g = game.UserInputService:CreateVirtualInput(), game.GuiService
local function p() v:SendKey(true, Enum.KeyCode.Right, false); task.wait(0.05); v:SendKey(false, Enum.KeyCode.Right, false); task.wait(0.05) end
task.wait(0.05); g.SelectedObject = b1; p(); assert(g.SelectedObject == b1, "ScreenGui stops selection at its boundary"); s.SelectionBehaviorRight = Enum.SelectionBehavior.Escape; p(); assert(g.SelectedObject == b2, "ScreenGui allows selection to escape")
g.SelectedObject = nil; s:Destroy(); o:Destroy(); return true
]=],
	},
	{ "held selection repeats and stops on release", require "./fixtures/input-selection-repeat" },
	{
		"navigation reevaluates shared ancestors after visibility interaction and ancestry changes",
		[=[
local g, s, v = game.GuiService, Instance.new("ScreenGui"), game.UserInputService:CreateVirtualInput(); s.IgnoreGuiInset, s.Parent = true, game.Players.LocalPlayer.PlayerGui
local dis = s:Clone(); dis.Enabled, dis.Parent = false, s.Parent
local function btn(x, p) local b = Instance.new("TextButton"); b.Text, b.Size, b.Position, b.Parent = "", UDim2.fromOffset(30, 30), UDim2.fromOffset(x, 0), p; return b end
local src, out, par, f = btn(0, s), btn(120, s), Instance.new("Frame"), Instance.new("Folder"); par.Size, par.Visible, par.Parent, f.Parent = UDim2.fromOffset(100, 100), false, s, par
local ins = btn(60, f); btn(90, f)
local function right(want) task.wait(0.05); g.SelectedObject = src; v:SendKey(true, Enum.KeyCode.Right, false); task.wait(0.05); v:SendKey(false, Enum.KeyCode.Right, false); task.wait(0.05); assert(g.SelectedObject == want, "selection reflects current ancestor eligibility") end
right(out); par.Visible = true; right(ins); par.Interactable = false; right(out); par.Interactable, par.Parent = true, dis; right(out); dis.Enabled = true; right(ins)
par.Parent = s; ins.Selectable = false; right(f:GetChildren()[2]); g.SelectedObject = nil; s:Destroy(); dis:Destroy(); return true
]=],
	},
	{ "idle gamepad state exposes each control", require "./fixtures/input-gamepad-state" },
	{ "input queries answer for every code and kind", require "./fixtures/input-queries" },
	{ "mouse events keep the engine order", require "./fixtures/input-mouse-order" },
	{ "action teardown retains its last preferred binding", require "./fixtures/input-action-teardown" },
	{ "pointer focus respects native GUI barriers", require "./fixtures/input-pointer-focus" },
	{ "text selections edit complete byte ranges", require "./fixtures/input-text-editing" },
	{ "directional selection prioritizes overlapping rectangles", require "./fixtures/input-selection-geometry" },
	{ "GuiService Select chooses eligible descendants by order", require "./fixtures/input-gui-select" },
}

for _, row in probeRows do
	local name, source, pad = tostring(row[1]), tostring(row[2]), row[3] == true
	it(name, function(own)
		local w = W.world(own, { name = "SelectionNavigation", controller = pad })
		expect({ w.service.KeyboardEnabled, w.service.MouseEnabled }):toEqual { w.prior.keyboard, w.prior.mouse }
		expect(W.runChunk(own, w, "input-selection-navigation", source, 600)):toBe(true)
		local restored: unknown = nil
		local conn = w.service:GetPropertyChangedSignal("PreferredInput"):Connect(function()
			restored = w.m(w.service, "GetLastInputType")
		end)
		w.input.close()
		conn:Disconnect()
		if pad then
			expect(restored ~= nil):toBe(true)
		end
		expect({ w.service.GamepadEnabled, w.service.PreferredInput }):toEqual { w.prior.gamepad, w.prior.preferred }
	end)
end

it("selection signals stay in the environment that owns the service", function(own)
	local b1, b2 = Lute.fixture.bridge(), Lute.fixture.bridge()
	own(b1.close)
	own(b2.close)
	local env, s = b1.environment, b1.placeEngine().service "GuiService"
	local localBtn, foreignBtn = env.createInstance "TextButton", b2.environment.createInstance "TextButton"
	local gained, lost = W.count(env, localBtn, "SelectionGained"), W.count(env, localBtn, "SelectionLost")
	local foreign = W.log(b2.environment, foreignBtn, { "SelectionGained", "SelectionLost" })
	s.SelectedObject = foreignBtn
	expect(s.SelectedObject):toBe(foreignBtn)
	s.SelectedObject = localBtn
	s.SelectedObject = foreignBtn
	s.SelectedObject = nil
	expect({ gained(), lost(), #foreign, env.errors, b2.environment.errors }):toEqual { 1, 1, 0, {}, {} }
end)

it("selection transfers emit gained and lost once with the current selection", function(own)
	local bridge = Lute.fixture.bridge(nil, { ui = { selection = "native" } })
	own(bridge.close)
	local env, engine = bridge.environment, bridge.placeEngine()
	local screen =
		env.createInstance("ScreenGui", { Parent = env.createEngineInstance("PlayerGui", { Parent = engine.game }) })
	local f1 = env.createInstance("TextButton", { Name = "first", Parent = screen })
	local f2 = env.createInstance("TextButton", { Name = "second", Parent = screen })
	local s = engine.service "GuiService"
	local events = W.log(env, { f1, f2 }, { "SelectionGained", "SelectionLost" }, function(t, ev)
		local sel = s.SelectedObject
		return `{env.nameOf(t)}:{ev}:{if Roblox.isInstance(sel) then env.nameOf(Roblox.assertInstance(sel)) else "nil"}`
	end)
	s.SelectedObject = f1
	s.SelectedObject = f1
	env.publish(s, "SelectedObject", f2)
	s.SelectedObject = nil
	expect(events):toEqual {
		"first:SelectionGained:first",
		"first:SelectionLost:second",
		"second:SelectionGained:second",
		"second:SelectionLost:nil",
	}
	f1.Selectable = false
	s.SelectedObject = f1
	s.SelectedObject = nil
	expect(#events):toBe(4)
end)

return nil
