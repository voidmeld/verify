--!strict

local Test = require "./harness"
local Brief = require "./brief"
local F = require "./lib/ui-fixture"
local constant, describe, it, expect = Brief.constant, Test.describe, Test.it, Test.expect
local Environment = require "../src/roblox/environment"
local Kit = require "./lib/layout-fixture"
local box = Kit.box
local fixture, ctrl, mk = F.layoutEnv, F.attachLayout, F.mk
local O, S, U2, U, V, V0, E = F.O, F.S, F.U2, F.U, F.V, F.T.Vector2.zero, F.E

describe("simulated GUI layout", function()
	it("can explicitly exclude decorative world layers while refusing interactive world controls", function()
		local env = fixture()
		env.defineClass("LayerCollector", { super = "Instance", properties = { Enabled = true } })
		env.defineClass("BillboardGui", { super = "LayerCollector" })
		env.defineClass("GuiButton", { super = "GuiObject" })
		env.defineClass("InteractiveControl", { super = "GuiButton" })
		local root = env.createInstance "Folder"
		local screen = mk(env, "ScreenGui", root)
		local btn = mk(env, "TextButton", screen, { Size = O(100, 100) })
		local bill = mk(env, "BillboardGui", root, { Enabled = true })
		local deco = mk(env, "Frame", bill, { Active = false, Selectable = false })
		local layout = ctrl(env, screen, { ignoreDecorativeWorldGui = true })
		layout.step()
		expect({ bill.Enabled, layout.objectsAtPosition(root, 20, 20) }):toEqual { true, { btn } }
		deco.Active = true
		expect(function()
			layout.objectsAtPosition(root, 20, 20)
		end):toThrow "requires BillboardGui"
		deco.Active = false
		local ctl = mk(env, "InteractiveControl", deco)
		expect(function()
			layout.objectsAtPosition(root, 20, 20)
		end):toThrow "requires BillboardGui"
		ctl.Visible = false
		expect(layout.objectsAtPosition(root, 20, 20)):toEqual { btn }
	end)

	it("excludes disabled world GUI layers but refuses enabled unsupported input", function()
		local env = fixture()
		env.defineClass("LayerCollector", { super = "Instance", properties = { Enabled = true } })
		env.defineClass("BillboardGui", { super = "LayerCollector", properties = { Enabled = false } })
		local root = env.createInstance "Folder"
		local screen = mk(env, "ScreenGui", root)
		local btn = mk(env, "TextButton", screen, { Size = O(100, 100) })
		local bill = mk(env, "BillboardGui", root, { Enabled = false })
		mk(env, "TextButton", bill, { Size = O(100, 100) })
		local layout = ctrl(env, screen)
		layout.step()
		expect({ layout.objectsAtPosition(root, 20, 20), layout.objectsAtPosition(root, 20, 20, { btn }) }):toEqual {
			{ btn },
			{ btn },
		}
		bill.Enabled = true
		expect(function()
			layout.objectsAtPosition(root, 20, 20)
		end):toThrow "requires BillboardGui"
	end)

	it("gradient offsets keep layout cached while callback geometry writes reflow", function()
		local env = fixture()
		env.defineClass("UIGradient", { super = "Instance", properties = { Offset = V0 } })
		local root = box(env, nil, 100, 100)
		local grad, reads = mk(env, "UIGradient", root), 0
		local layout = ctrl(env, root, {
			read = function(o, p)
				reads += 1
				return env.propertyOf(o, p)
			end,
		})
		layout.step()
		layout.step()
		local before = reads
		for _, prop in
			{
				"BackgroundTransparency",
				"BackgroundColor3",
				"TextTransparency",
				"TextColor3",
				"ImageTransparency",
				"ImageColor3",
				"GroupTransparency",
				"GroupColor3",
			}
		do
			root[prop] = 0.5
			layout.step()
			expect(reads):toBe(before)
		end
		grad.Offset = V(0.5, 0)
		layout.step()
		expect(reads):toBe(before)
		local conn = grad:GetPropertyChangedSignal("Offset"):Connect(function()
			root.Size = O(200, 80)
		end)
		grad.Offset = V(1, 0)
		layout.step()
		expect({ reads > before, root.AbsoluteSize }):toEqual { true, V(200, 80) }
		conn:Disconnect()
		layout.close()
		root:Destroy()
	end)

	it("publication callbacks and later steps use current sizes", function()
		local env = fixture()
		local root = box(env, nil, 100, 100)
		local child = mk(env, "Frame", root, { Size = S(0.5, 0.5) })
		local layout = ctrl(env, root)
		local conn = root:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			child.Size = S(0.75, 0.5)
		end)
		layout.step()
		expect(child.AbsoluteSize):toEqual(V(75, 50))
		conn:Disconnect()
		root.Size, child.Size = O(200, 80), S(0.25, 0.5)
		layout.step()
		expect(child.AbsoluteSize):toEqual(V(50, 40))
	end)

	it("a failed measurement does not retain sizes for the next step", function()
		local env = fixture()
		local root = box(env, nil, 100, 100)
		local child, fail = mk(env, "Frame", root, { Size = S(0.5, 0.5) }), true
		local layout = ctrl(env, root, {
			read = function(o, p)
				if fail and o == child and p == "Size" then
					error("measurement failed", 0)
				end
				return env.propertyOf(o, p)
			end,
		})
		expect(layout.step):toThrow "measurement failed"
		expect(env.propertyOf(root, "AbsoluteSize")):toBe(nil)
		fail, root.Size = false, O(200, 80)
		layout.step()
		expect(child.AbsoluteSize):toEqual(V(100, 40))
	end)

	it("wrapped, aligned and overflowing spacing matches native positions", function()
		for _, row in
			{
				{ "Left", false, 101, V(-0.5, 0), V(101, 20) },
				{ "Center", false, 20, V(40, 0), V(20, 20) },
				{ "Left", true, 20, V(40, 0), V(20, 20) },
			}
		do
			local env = fixture()
			local root = box(env, nil, 100, 100)
			local list = mk(env, "UIListLayout", root, {
				FillDirection = "Horizontal",
				HorizontalFlex = "SpaceEvenly",
				HorizontalAlignment = row[1],
				Wraps = row[2],
			})
			local w = row[3]
			assert(type(w) == "number")
			local child = box(env, root, w, 20)
			ctrl(env, root).step()
			expect({
				env.propertyOf(root, "AbsoluteSize"),
				env.propertyOf(child, "AbsolutePosition"),
				env.propertyOf(list, "AbsoluteContentSize"),
			}):toEqual {
				V(100, 100),
				row[4],
				row[5],
			}
		end
	end)

	it("rounds fractional hit coordinates to the nearest pixel as Studio 0.744 does", function()
		local env = fixture()
		local root = env.createInstance "ScreenGui"
		local b = box(env, root, 10, 10, { Position = O(100, 100) })
		local layout, got: { boolean } = ctrl(env, root), {}
		layout.step()
		for _, dx in { -0.6, -0.5, -0.4, 0, 9.4, 9.5, 9.6, 10, 10.4, 10.5, 10.6 } do
			table.insert(got, table.find(layout.objectsAtPosition(root, 100 + dx, 105), b) ~= nil)
		end
		expect(got):toEqual { false, true, true, true, true, true, true, true, true, false, false }
	end)

	it("matches Studio 0.744 Global and Sibling rectangular hit order", function()
		local env = fixture()
		local root = env.createInstance("ScreenGui", { ZIndexBehavior = E.ZIndexBehavior.Global })
		local base = mk(env, "TextButton", root, { Position = O(180, 120), Size = O(100, 80), ZIndex = 10 })
		local child = box(env, base, 40, 40, { Position = O(10, 10), ZIndex = 1 })
		local over = box(env, root, 100, 80, { Position = O(180, 120), ZIndex = 5, BackgroundTransparency = 1 })
		local layout = ctrl(env, root)
		layout.step()
		local function at(c: { Environment.Instance }?)
			return layout.objectsAtPosition(root, 200, 140, c)
		end
		expect({ at(), at { base, child } }):toEqual { { base, over, child }, { base, child } }
		root.ZIndexBehavior = E.ZIndexBehavior.Sibling
		expect({ at(), at { base, child } }):toEqual { { child, base, over }, { child, base } }
		over.ZIndex = 10
		expect(at()):toEqual { over, child, base }
		root.ZIndexBehavior = E.ZIndexBehavior.Global
		expect(at()):toEqual { over, base, child }
		base.Interactable = false
		expect({ at(), at { base } }):toEqual { { over, base, child }, { base } }
	end)

	it("matches native inclusive edges, clipping and hidden hit exclusion", function()
		local env = fixture()
		local root = env.createInstance "ScreenGui"
		local base = box(env, root, 100, 80, { Position = O(180, 120) })
		local child = box(env, base, 60, 40, { Position = O(80, 10) })
		local layout = ctrl(env, root)
		layout.step()
		local function at(x: number, y: number, c: { Environment.Instance }?)
			return layout.objectsAtPosition(root, x, y, c)
		end
		expect({ at(280, 180), at(200, 200), at(281, 180), at(300, 140), at(300, 140, { child }) }):toEqual {
			{ base },
			{ base },
			{},
			{ child },
			{ child },
		}
		base.ClipsDescendants = true
		expect({ at(300, 140), at(300, 140, { child }) }):toEqual { {}, {} }
		base.Visible = false
		expect({ at(200, 140), at(270, 140, { child }) }):toEqual { {}, {} }
		base.Visible, root.Enabled = true, false
		expect({ at(200, 140), at(270, 140, { child }) }):toEqual { {}, {} }
		root.Enabled, child.Parent = true, root
		layout.step()
		expect(at(100, 20, { child })):toEqual { child }
		child:Destroy()
		expect(at(200, 140, { child })):toEqual {}
		local rot = box(env, root, 100, 20, { Position = O(100, 100), Rotation = 90 })
		layout.step()
		expect({ at(150, 65, { rot }), at(105, 110, { rot }) }):toEqual { { rot }, {} }
	end)

	it("matches native scale and padding observations at a nonzero screen origin", function()
		local env = fixture()
		local root = env.createInstance "ScreenGui"
		local parent = box(env, root, 200, 100, { Position = O(10, 20) })
		local child = mk(
			env,
			"Frame",
			parent,
			{ Position = U2(0.5, 3, 0.25, 4), Size = U2(0.5, 7, 0.5, 9), AnchorPoint = V(0.5, 0.5) }
		)
		local layout = ctrl(env, root, { origin = constant { X = 0, Y = -58 } })
		layout.step()
		expect({ parent.AbsolutePosition, child.AbsolutePosition, child.AbsoluteSize }):toEqual {
			V(10, -38),
			V(59.5, -38.5),
			V(107, 59),
		}
		mk(env, "UIScale", parent, { Scale = 0.5 })
		layout.step()
		expect({ parent.AbsolutePosition, parent.AbsoluteSize, child.AbsolutePosition, child.AbsoluteSize }):toEqual {
			V(10, -38),
			V(100, 50),
			V(34.75, -38.25),
			V(53.5, 29.5),
		}
		mk(env, "UIPadding", parent, { PaddingLeft = U(0, 10), PaddingTop = U(0, 6) })
		layout.step()
		expect({ child.AbsolutePosition, child.AbsoluteSize }):toEqual { V(38.5, -35.25), V(51, 28) }
	end)

	it("resolves nested scale, offsets and anchor points on each frame", function()
		local env = fixture()
		local root = env.createInstance "ScreenGui"
		local parent = box(env, root, 200, 100, { Position = O(10, 20) })
		local child = mk(
			env,
			"Frame",
			parent,
			{ Position = U2(0.5, 3, 0.25, 4), Size = U2(0.5, 7, 0.5, 9), AnchorPoint = V(0.5, 0.5) }
		)
		local layout = ctrl(env, root)
		layout.step()
		expect({ child.AbsoluteSize, child.AbsolutePosition }):toEqual { V(107, 59), V(59.5, 19.5) }
		parent.Size = O(300, 200)
		layout.step()
		expect({ child.AbsoluteSize, child.AbsolutePosition }):toEqual { V(157, 109), V(84.5, 19.5) }
	end)

	it("lays out visible siblings in stable order with padding and alignment", function()
		local env = fixture()
		local root = box(env, nil, 200, 100)
		mk(
			env,
			"UIPadding",
			root,
			{ PaddingLeft = U(0, 10), PaddingRight = U(0, 10), PaddingTop = U(0, 6), PaddingBottom = U(0, 4) }
		)
		local list = mk(env, "UIListLayout", root, {
			FillDirection = "Horizontal",
			SortOrder = "LayoutOrder",
			Padding = U(0, 8),
			HorizontalAlignment = "Center",
			VerticalAlignment = "Bottom",
		})
		local a, b = box(env, root, 40, 20), box(env, root, 20, 30)
		box(env, root, 100, 100, { Visible = false })
		ctrl(env, root).step()
		expect({ a.AbsolutePosition, b.AbsolutePosition, list.AbsoluteContentSize }):toEqual {
			V(66, 76),
			V(114, 66),
			V(68, 30),
		}
	end)

	it("scales descendants and applies minimum and maximum size constraints", function()
		local env = fixture()
		local root = box(env, nil, 200, 100)
		mk(env, "UIScale", root, { Scale = 0.5 })
		local child = mk(env, "Frame", root, { Size = U2(0.5, 10, 1, 20) })
		mk(env, "UISizeConstraint", child, { MinSize = V(120, 0), MaxSize = V(200, 80) })
		ctrl(env, root).step()
		expect({ root.AbsoluteSize, child.AbsoluteSize }):toEqual { V(100, 50), V(60, 40) }
	end)
end)

return nil
