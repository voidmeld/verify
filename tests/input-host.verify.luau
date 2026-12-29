--!strict

local Test = require "./harness"
local Brief = require "./brief"
local W = require "./lib/input-world"
local Input = require "../src/roblox/input-host"
local Environment = require "../src/roblox/environment"
local Kit = require "./lib/pointer-fixture"
local owned = Kit.owned
local describe, it, expect, constant, count = Test.describe, Test.it, Test.expect, Brief.constant, W.count

describe("semantic input adapter", function()
	it("idle frames need no pointer geometry before movement", function(own)
		local f, queried = owned(own), 0
		local b = Input.simulated(f.env, {
			playerGui = f.gui,
			inputService = f.service,
			inset = constant { X = 0, Y = 0 },
			library = f.lib,
			activationWindowSeconds = 0.5,
			layout = {
				step = function() end,
				flush = function() end,
				close = function() end,
				objectsAtPosition = function()
					queried += 1
					return {}
				end,
			},
		})
		own(b.close)
		f.env.step(1 / 60)
		expect(queried):toEqual(0)
	end)

	it("native nonmatching Tab and Thumbstick contexts preserve pointer routing", function(own)
		local f = owned(own, true)
		local tab, tabAct = f.bind({ KeyCode = f.lib.Enum.KeyCode.Tab }, "Bool", { Priority = 1500 })
		local thumb, thAct = f.bind({ KeyCode = f.lib.Enum.KeyCode.Thumbstick1 }, "Direction2D", { Priority = 30 })
		local changes, clicks =
			W.log(f.env, { tabAct, thAct }, { "Pressed", "Released", "StateChanged" }),
			count(f.env, f.base, "Activated")
		for i = 0, 7 do
			tab.Enabled, thumb.Enabled = i % 2 == 1, math.floor(i / 2) % 2 == 1
			tab.Sink, thumb.Sink = i >= 4, i >= 4
			f.env.step(0.01)
			f.click()
		end
		expect({ #changes, clicks(), f.env.errors }):toEqual { 0, 8, {} }
	end)

	it("unmeasured automatic mouse movement bindings still refuse input before dispatch", function(own)
		local f = owned(own, true)
		f.bind { KeyCode = f.lib.Enum.KeyCode.MouseDelta }
		local events = count(f.env, f.service, "InputBegan")
		assert(not pcall(f.ptr, 200, 140, true) and events() == 0)
	end)

	it("UIButton and MouseLeftButton bindings drive Bool actions under native gating rules", function(own)
		local f1, fired1: { boolean } = owned(own, true), {}
		local _, act1 = f1.bind { UIButton = f1.base }
		f1.env.fake("InputAction.Fire", function(_: unknown, v: boolean)
			table.insert(fired1, v)
		end)
		f1.click(200, 140, 0.01)
		f1.env.step(0.01)
		expect(fired1):toEqual { true, false }
		act1.Enabled = false
		f1.click()
		expect(#fired1):toBe(2)

		local f, fired: { boolean } = owned(own, true), {}
		local ctx, act, bind = f.bind { KeyCode = f.lib.Enum.KeyCode.MouseLeftButton }
		f.env.fake("InputAction.Fire", function(_: unknown, v: boolean)
			table.insert(fired, v)
		end)
		f.ptr(200, 140, true)
		f.ptr(600, 400, false)
		expect(fired):toEqual {}
		f.ptr(600, 400, true)
		f.ptr(200, 140, false)
		expect(fired):toEqual { true, false }
		for _, off in { "context", "action", "scriptable" } do
			ctx.Enabled, act.Enabled = off ~= "context", off ~= "action"
			bind.Type = f.lib.Enum.InputBindingType[if off == "scriptable" then "Scriptable" else "Automatic"]
			f.click(600, 400)
		end
		expect({ fired, f.env.errors }):toEqual { { true, false }, {} }
	end)

	it(
		"VirtualInput clicks without a preceding move, accepts omitted/explicit counts, and keeps window counting",
		function(own)
			local f = owned(own)
			local acts, v, _, send = count(f.env, f.base, "Activated"), f.virtual()
			local at, btn = f.lib.Vector2.new(200, 140), f.lib.Enum.UserInputType.MouseButton1
			send(v, at, btn, true, 0)
			send(v, at, btn, false, 0)
			expect(acts()):toBe(0)
			f.env.step(1 / 60)
			assert(acts() == 1 and #f.env.errors == 0)

			local f2 = owned(own)
			local counts = W.log(f2.env, f2.base, "Activated", function(_, _, _, c)
				return tostring(c)
			end)
			local v2, move2, send2 = f2.virtual()
			local at2, btn2 = f2.lib.Vector2.new(200, 140), f2.lib.Enum.UserInputType.MouseButton1
			move2(v2, at2)
			for _, row in { { -1, 1 / 60, 0 }, { 0, 0.02, 0.6 }, { 1, 0.02, 0 }, { 1, 1 / 60, 0.6 } } do
				if row[3] > 0 then
					f2.env.step(row[3])
				end
				if row[1] < 0 then
					send2(v2, at2, btn2, true)
					send2(v2, at2, btn2, false)
				else
					send2(v2, at2, btn2, true, row[1])
					send2(v2, at2, btn2, false, row[1])
				end
				f2.env.step(row[2])
			end
			expect(counts):toEqual { "0", "0", "1", "0" }
		end
	)

	it("captured release timing counts repeated activation per target and resets after a long hold", function(own)
		local f = owned(own)
		local other = assert(f.base:Clone())
		other.Name, other.Position, other.Parent = "Other", f.lib.UDim2.fromOffset(450, 120), f.screen
		local counts = W.log(f.env, { f.base, other }, "Activated", function(t, _, _, c)
			return `{t.Name}:{c}`
		end)
		for _, s in { { 200, 0.1 }, { 200, 0.1 }, { 470, 0.1 }, { 200, 0.6 }, { 200, 0 } } do
			f.click(s[1])
			if s[2] > 0 then
				f.env.step(s[2])
			end
		end
		f.click(200, 140, 0.8)
		f.click(200)
		expect(counts):toEqual { "Base:0", "Base:1", "Other:0", "Base:2", "Base:0", "Base:0", "Base:1" }
	end)

	it("virtual input and typed pointer operations share the same press state", function(own)
		local f = owned(own)
		local v1, move, send = f.virtual()
		local v2, _, send2 = f.virtual()
		assert(
			v1:IsA "VirtualInput"
				and not v1:IsA "Instance"
				and v2 ~= v1
				and not Environment.isInstance(v1)
				and f.env.propertyOf(v1, "Destroy") == nil
				and f.env.propertyOf(v1, "Parent") == nil
		)
		local at, btn = f.lib.Vector2.new(200, 140), f.lib.Enum.UserInputType.MouseButton1
		local function held(): { Environment.Instance }
			local raw, out: { Environment.Instance } = W.m(f.env, f.service, "GetMouseButtonsPressed"), {}
			assert(type(raw) == "table")
			for _, x in raw do
				table.insert(out, Environment.assertInstance(x))
			end
			return out
		end
		move(v1, at)
		expect(#held()):toEqual(0)
		send(v1, at, btn, true, 0)
		assert(not pcall(send, v1, at, btn, true, 0))
		f.env.step(1 / 60)
		local down = held()
		assert(
			#down == 1
				and down[1].UserInputType == btn
				and not pcall(send2, v2, at, btn, true, 0)
				and not pcall(f.ptr, 200, 140, true)
		)
		f.ptr(200, 140, false)
		assert(#held() == 0 and not pcall(send, v1, at, btn, false, 0))
	end)

	it("stationary scene changes invalidate hover silently until explicit movement", function(own)
		local f = owned(own)
		local v, move = f.virtual()
		local at = f.lib.Vector2.new(200, 140)
		move(v, at)
		f.env.step(1 / 60)
		local leaves, enters, chg =
			count(f.env, f.base, "MouseLeave"),
			count(f.env, f.base, "MouseEnter"),
			count(f.env, f.service, "InputChanged")
		for _, vis in { false, true } do
			f.base.Visible = vis
			f.env.step(1 / 60)
		end
		assert(leaves() == 0 and enters() == 0 and chg() == 0)
		for i = 1, 2 do
			move(v, at)
			f.env.step(1 / 60)
			assert(enters() == 1 and chg() == i)
		end
	end)
end)

return nil
