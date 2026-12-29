--!strict

local Test = require "./harness"
local Brief = require "./brief"
local W = require "./lib/input-world"
local Input = require "../src/roblox/input-host"
local Environment = require "../src/roblox/environment"
local Kit = require "./lib/pointer-fixture"
local pointerFixture, owned = Kit.pointerFixture, Kit.owned
local describe, it, expect, constant, count = Test.describe, Test.it, Test.expect, Brief.constant, W.count

describe("semantic input adapter", function()
	it("button input displacement follows button events while virtual movement Delta stays zero", function(own)
		local f = owned(own)
		local dev, move, send = f.virtual()
		local deltas: { unknown }, began: Environment.Instance? = {}, nil
		for _, n in { "InputBegan", "InputChanged", "InputEnded" } do
			f.env.event(f.service, n):Connect(function(v)
				local o = Environment.assertInstance(v)
				table.insert(deltas, o.Delta)
				began = if n == "InputBegan" and began == nil then o else began
			end)
		end
		local btn, v2, v3, z =
			f.lib.Enum.UserInputType.MouseButton1, f.lib.Vector2.new, f.lib.Vector3.new, f.lib.Vector3.zero
		for i, s in
			{
				{ 200, 140, 0 },
				{ 200, 140, 1 },
				{ 210, 150, 0 },
				{ 210, 150, -1 },
				{ 230, 170, 0 },
				{ 230, 170, 1 },
				{ 230, 170, -1 },
			}
		do
			if s[3] == 0 then
				move(dev, v2(s[1], s[2]))
			else
				send(dev, v2(s[1], s[2]), btn, s[3] > 0, 0)
			end
			f.env.step(1 / 60)
			if i == 3 then
				expect(assert(began).Position):toEqual(v3(200, 82, 0))
			end
		end
		expect(deltas):toEqual { z, v3(200, 140, 0), z, v3(10, 10, 0), z, v3(20, 20, 0), z }
	end)

	it("matches native pointer press and release delivery through coordinate hit testing", function(own)
		local f, began: unknown, ended: unknown = owned(own), nil, nil
		local log = W.log(f.env, { f.overlay, f.child, f.base }, { "InputBegan", "InputEnded" }, function(o, k, v)
			local i = Environment.assertInstance(v)
			if i.UserInputType ~= f.lib.Enum.UserInputType.MouseButton1 then
				return nil
			end
			if k == "InputBegan" then
				began = i
			else
				ended = i
			end
			return `{o.Name}.{k}`
		end)
		W.log(f.env, f.base, { "MouseButton1Down", "MouseButton1Click", "MouseButton1Up", "Activated" }, function(_, e)
			return "Base." .. e
		end, log)
		f.click()
		expect(log):toEqual {
			"Base.MouseButton1Down",
			"Overlay.InputBegan",
			"Child.InputBegan",
			"Base.InputBegan",
			"Base.MouseButton1Click",
			"Base.MouseButton1Up",
			"Base.Activated",
			"Overlay.InputEnded",
			"Child.InputEnded",
			"Base.InputEnded",
		}
		local i = Environment.assertInstance(began)
		assert(
			began == ended
				and i:IsA "InputObject"
				and i.Position == f.lib.Vector3.new(200, 82, 0)
				and i.UserInputState == f.lib.Enum.UserInputState.End
		)
	end)

	it("handles inactive buttons, outside releases, and noninteractable ancestry", function(own)
		local f1 = owned(own)
		f1.base.Active = false
		local clicked, act1 = count(f1.env, f1.base, "MouseButton1Click"), count(f1.env, f1.base, "Activated")
		f1.click()
		assert(clicked() == 1 and act1() == 0)

		local f2 = owned(own)
		local act2 = count(f2.env, f2.base, "Activated")
		local ended = W.log(f2.env, f2.base, "InputEnded", function(_, _, v)
			return if Environment.assertInstance(v).UserInputType == f2.lib.Enum.UserInputType.MouseButton1
				then "e"
				else nil
		end)
		f2.ptr(200, 140, true)
		f2.ptr(400, 300, false)
		assert(act2() == 0 and #ended == 1)

		local f3 = owned(own)
		f3.base.Interactable = false
		local began = W.log(f3.env, { f3.base, f3.child }, "InputBegan")
		f3.click()
		expect({ W.m(f3.env, f3.gui, "GetGuiObjectsAtPosition", 200, 82), #began }):toEqual {
			{ f3.overlay, f3.child, f3.base },
			0,
		}
	end)

	it("close cancels retained input, releases owned objects, and preserves later overrides", function(own)
		local f = pointerFixture()
		f.virtual()
		f.virtual()
		local baseline, act = f.env.liveObjects(), count(f.env, f.base, "Activated")
		f.ptr(200, 140, true)
		f.backend.close()
		f.backend.close()
		assert(
			f.service.CreateVirtualInput == nil
				and f.gui.GetGuiObjectsAtPosition == nil
				and act() == 0
				and f.env.liveObjects() == baseline - 4
				and not pcall(f.ptr, 200, 140, false)
		)
		f.cleanup()
		assert(f.env.liveObjects() == 0 and f.env.liveConnections() == 0)

		local f2 = owned(own)
		local restore = f2.env.fakeOn(f2.service, "GetLastInputType", constant "later-owner")
		f2.backend.close()
		expect((W.m(f2.env, f2.service, "GetLastInputType"))):toEqual "later-owner"
		restore()
		expect(f2.service.GetLastInputType):toEqual(nil)
	end)

	it("unsupported geometry fails before the next press", function(own)
		local f = owned(own)
		local presses = count(f.env, f.base, "MouseButton1Down")
		f.click()
		f.base.Rotation, f.base.ClipsDescendants = 10, true
		f.click()
		f.base.SizeConstraint = "RelativeXX"
		f.click()
		expect(presses()):toEqual(3)
		f.env.defineClass("UITableLayout", { super = "Instance" })
		f.env.createInstance("UITableLayout", { Parent = f.base })
		assert(not pcall(f.ptr, 200, 140, true) and presses() == 3)
	end)

	it("rejects malformed keys, pointers and text and forwards typed input through registry", function()
		local badKeys: { unknown } = { {}, { code = "", down = true }, { code = "A", down = 1 } }
		for _, v in badKeys do
			expect((pcall(Input.key.input, v))):toEqual(false)
		end
		local badPtrs: { unknown } = {
			{ x = math.huge, y = 1, button = "left", down = true },
			{ x = math.huge - math.huge, y = 1, button = "left", down = true },
			{ x = 1, y = 2, button = "extra", down = true },
			{ x = 1, y = 2, button = "left", down = "yes" },
		}
		for _, v in badPtrs do
			expect((pcall(Input.pointer.input, v))):toEqual(false)
		end
		expect({
			(pcall(Input.text.input, 1)),
			Input.pointer.input({ x = 0, y = -1, button = "middle", down = false }).y,
		}):toEqual { false, -1 }

		local got: W.Log = {}
		local reg = Input.registry {
			key = function(v)
				table.insert(got, v.code)
			end,
			pointer = function(v)
				table.insert(got, v.button)
			end,
			text = function(v)
				if v == "fail" then
					error "backend failure"
				end
				table.insert(got, v)
			end,
			close = function() end,
		}
		local function run(n: string, p: unknown): unknown
			return reg.actions[n].run(p, { kind = "action", actor = "client", name = n, payload = p, deadline = 10 })
		end
		run("input.key", { code = "A", down = true })
		run("input.pointer", { x = 10, y = 20, button = "right", down = false })
		run("input.text", "hello")
		assert(
			table.concat(got, ",") == "A,right,hello"
				and not pcall(run, "input.text", "fail")
				and not pcall(run, "input.pointer", { x = math.huge })
				and #got == 3
		)
	end)
end)

return nil
