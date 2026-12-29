--!strict

local Test = require "./harness"
local Brief = require "./brief"
local Client = require "./client-probe"
local W = require "./lib/input-world"
local Roblox = require "../src/roblox"
local Lute = require "../src/lute"

local it, expect, constant = Test.it, Test.expect, Brief.constant

local PROBE = [==[
local UIS, log, pg = game:GetService("UserInputService"), {}, game.Players.LocalPlayer:WaitForChild("PlayerGui")
local function note(s) table.insert(log, s) end
local function ctx(n, pr, sink)
	local c, a, b = Instance.new("InputContext"), Instance.new("InputAction"), Instance.new("InputBinding")
	c.Name, c.Priority, c.Sink, a.Name, a.Parent, b.KeyCode, b.Parent = n, pr, sink, n .. "Action", c, Enum.KeyCode.E, a
	a.Pressed:Connect(function() note(n .. " Pressed") end); a.Released:Connect(function() note(n .. " Released") end)
	a.StateChanged:Connect(function(v) note(n .. " StateChanged " .. tostring(v)) end); c.Parent = pg; return c
end
local low, high, v = ctx("Low", 1, false), ctx("High", 10, true), UIS:CreateVirtualInput()
local c1 = UIS.InputBegan:Connect(function(i, gp) note(`UIS Began {i.KeyCode.Name} gp={gp}`) end)
local c2 = UIS.InputEnded:Connect(function(i, gp) note(`UIS Ended {i.KeyCode.Name} gp={gp}`) end)
local function tap(k, w1, w2) v:SendKey(true, k, false); task.wait(w1 or 0.05); v:SendKey(false, k, false); task.wait(w2 or 0.05) end
v:SendKey(true, Enum.KeyCode.E, false); note("after down (sync)"); task.wait(0.1); v:SendKey(false, Enum.KeyCode.E, false); task.wait(0.1)
high.Sink = false; tap(Enum.KeyCode.E, 0.1, 0.1); low:Destroy(); high:Destroy()
local g, box, c, a, b = Instance.new("ScreenGui"), Instance.new("TextBox"), Instance.new("InputContext"), Instance.new("InputAction"), Instance.new("InputBinding")
g.Parent, box.Size, box.Text, box.ClearTextOnFocus, box.Parent = pg, UDim2.fromOffset(200, 40), "", false, g
c.Priority, a.Parent, b.KeyCode, b.Parent = 1, c, Enum.KeyCode.E, a; a.Pressed:Connect(function() note("Action Pressed") end); c.Parent = pg
box.FocusLost:Connect(function(e) note(`FocusLost enter={e} text={box.Text}`) end); box:GetPropertyChangedSignal("Text"):Connect(function() note("Text=" .. box.Text) end)
c2:Disconnect(); task.wait(0.1); box:CaptureFocus(); task.wait(0.1); tap(Enum.KeyCode.E); v:SendTextInput("hi"); task.wait(0.1)
tap(Enum.KeyCode.Backspace); tap(Enum.KeyCode.Return, 0.05, 0.1); note(`focused={box:IsFocused()} final={box.Text}`); tap(Enum.KeyCode.E); c1:Disconnect(); g:Destroy(); c:Destroy()
local function names() local t = {}; for _, k in UIS:GetKeysPressed() do table.insert(t, k.KeyCode.Name) end; return table.concat(t, ",") end
v:SendKey(true, Enum.KeyCode.Z, false); task.wait(0.3); v:SendKey(true, Enum.KeyCode.C, false); task.wait(0.3)
note(`ZC={names()} Z={UIS:IsKeyDown(Enum.KeyCode.Z)} Q={UIS:IsKeyDown(Enum.KeyCode.Q)}`)
v:SendKey(false, Enum.KeyCode.Z, false); task.wait(0.3); note("C=" .. names()); v:SendKey(false, Enum.KeyCode.C, false); task.wait(0.3); note("none=" .. names()); return log
]==]

local STUDIO = "after down (sync) | UIS Began E gp=false | High Pressed | High StateChanged true | UIS Ended E gp=false"
	.. " | High Released | High StateChanged false | UIS Began E gp=false | High Pressed | High StateChanged true"
	.. " | Low Pressed | Low StateChanged true | UIS Ended E gp=false | High Released | High StateChanged false"
	.. " | Low Released | Low StateChanged false | UIS Began E gp=true | Text=hi | Text=h"
	.. " | UIS Began Backspace gp=true | FocusLost enter=true text=h | UIS Began Return gp=true"
	.. " | focused=false final=h | UIS Began E gp=false | Action Pressed | ZC=C,Z Z=true Q=false | C=C | none="

local function runProbe(own: W.Own, source: string): { string }
	local raw = W.runChunk(own, W.world(own, { name = "Keys", raise = true }), "input-keyboard", source, 600)
	assert(type(raw) == "table")
	local out: { string } = {}
	for _, item in raw do
		assert(type(item) == "string")
		table.insert(out, item)
	end
	return out
end

it("simulated keyboard input matches the Studio event order", function(own)
	expect(table.concat(runProbe(own, PROBE), " | ")):toBe(STUDIO)
end)

it("InputObject:IsModifierKeyDown reports the modifier keys held when it is asked", function(own)
	local got = runProbe(
		own,
		[[
local UIS, log = game:GetService("UserInputService"), {}; local v = UIS:CreateVirtualInput()
local c = UIS.InputBegan:Connect(function(i) if i.KeyCode == Enum.KeyCode.E then table.insert(log, `shift={i:IsModifierKeyDown(Enum.ModifierKey.Shift)} ctrl={i:IsModifierKeyDown(Enum.ModifierKey.Ctrl)}`) end end)
local function tap(k) v:SendKey(true, k, false); task.wait(0.05); v:SendKey(false, k, false); task.wait(0.05) end
tap(Enum.KeyCode.E); v:SendKey(true, Enum.KeyCode.RightShift, false); task.wait(0.05); tap(Enum.KeyCode.E)
v:SendKey(true, Enum.KeyCode.LeftControl, false); task.wait(0.05); tap(Enum.KeyCode.E)
v:SendKey(false, Enum.KeyCode.RightShift, false); task.wait(0.05); v:SendKey(false, Enum.KeyCode.LeftControl, false); task.wait(0.05); tap(Enum.KeyCode.E); c:Disconnect(); return log
]]
	)
	expect(got):toEqual {
		"shift=false ctrl=false",
		"shift=true ctrl=false",
		"shift=true ctrl=true",
		"shift=false ctrl=false",
	}
end)

it(
	"an InputObject built outside the host answers IsModifierKeyDown false without a host and from held keys with one",
	function(own)
		local snapshot = Lute.fixture.load()
		local bridge = Lute.fixture.bridge(
			snapshot,
			{ handlerErrors = "raise", layout = { roots = constant {}, viewport = constant { X = 800, Y = 600 } } }
		)
		own(bridge.close)
		local engine, env = bridge.placeEngine(), bridge.environment
		local runtime, lib = Client.runtime(own, bridge, engine, "Keys"), Roblox.reflectionSnapshot.library(snapshot)
		local obj, shift = env.createEngineInstance "InputObject", lib.Enum.ModifierKey.Shift
		local function ask(): unknown
			return (W.m(env, obj, "IsModifierKeyDown", shift))
		end
		expect(ask()):toBe(false)
		local input = Roblox.inputHost.simulated(env, {
			playerGui = assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui"),
			inputService = engine.service "UserInputService",
			layout = assert(bridge.layout),
			inset = constant { X = 0, Y = 0 },
			library = lib,
			activationWindowSeconds = 0.5,
		})
		expect(ask()):toBe(false)
		for _, down in { true, false } do
			input.key { code = "LeftShift", down = down }
			runtime.step(1 / 60)
			expect(ask()):toBe(down)
		end
		input.close()
		expect(ask()):toBe(false)
	end
)

it("composite directional keyboard bindings combine held keys and cancel opposite directions", function(own)
	local got = runProbe(
		own,
		[[
local ctx, act, b, v, log = Instance.new("InputContext"), Instance.new("InputAction"), Instance.new("InputBinding"), game:GetService("UserInputService"):CreateVirtualInput(), {}
ctx.Enabled, ctx.Parent, act.Type, act.Parent = true, game:GetService("Players").LocalPlayer, Enum.InputActionType.Direction2D, ctx
b.ClampMagnitudeToOne, b.Up, b.Down, b.Left, b.Right, b.Parent = false, Enum.KeyCode.W, Enum.KeyCode.S, Enum.KeyCode.A, Enum.KeyCode.D, act
local function send(k, d) v:SendKey(d, k, false); task.wait(0.05); local s = act:GetState(); table.insert(log, `{s.X},{s.Y}`) end
for _, s in { {Enum.KeyCode.W,true},{Enum.KeyCode.D,true},{Enum.KeyCode.S,true},{Enum.KeyCode.W,false},{Enum.KeyCode.D,false},{Enum.KeyCode.S,false} } do send(s[1], s[2]) end
b.ClampMagnitudeToOne = true; send(Enum.KeyCode.W, true); v:SendKey(true, Enum.KeyCode.D, false); task.wait(0.05)
table.insert(log, tostring(math.abs(act:GetState().Magnitude - 1) < 0.0001))
send(Enum.KeyCode.W, false); send(Enum.KeyCode.D, false); ctx.Enabled = false; send(Enum.KeyCode.W, true); ctx:Destroy(); return log
]]
	)
	expect(got):toEqual { "0,1", "1,1", "1,0", "1,-1", "0,-1", "0,0", "0,1", "true", "1,0", "0,0", "0,0" }
end)

return nil
