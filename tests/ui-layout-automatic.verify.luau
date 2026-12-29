--!strict

local Test = require "./harness"
local F = require "./lib/ui-fixture"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Kit = require "./lib/layout-fixture"
local box = Kit.box
local fixture, ctrl, mk = F.layoutEnv, F.attachLayout, F.mk
local O, S, U2, U, V, V0 = F.O, F.S, F.U2, F.U, F.V, F.T.Vector2.zero

describe("simulated GUI layout", function()
	it("matches Studio Client 2026-10-22 intrinsic column growth shrink and authored floor", function()
		local env = fixture()
		local root = box(env, nil, 10, 12, { AutomaticSize = "XY" })
		local list = mk(env, "UIListLayout", root, { Padding = U(0, 5) })
		local a, b = box(env, root, 40, 20), box(env, root, 60, 30)
		local layout = ctrl(env, root)
		layout.step()
		expect({ root.AbsoluteSize, list.AbsoluteContentSize }):toEqual { V(60, 55), V(60, 55) }
		b.Visible = false
		layout.step()
		expect({ root.AbsoluteSize, list.AbsoluteContentSize }):toEqual { V(40, 20), V(40, 20) }
		a.Size = O(80, 25)
		layout.step()
		expect({ root.AbsoluteSize, list.AbsoluteContentSize }):toEqual { V(80, 25), V(80, 25) }
		a:Destroy()
		layout.step()
		expect({ root.AbsoluteSize, list.AbsoluteContentSize }):toEqual { V(10, 12), V(0, 0) }
	end)

	it("matches Studio Client 2026-10-22 positioned child and intrinsic padding", function()
		local env = fixture()
		local root = box(env, nil, 10, 12, { AutomaticSize = "XY" })
		box(env, root, 40, 20, { Position = O(7, 9) })
		local layout = ctrl(env, root)
		layout.step()
		expect(root.AbsoluteSize):toEqual(V(47, 29))
		mk(
			env,
			"UIPadding",
			root,
			{ PaddingLeft = U(0, 3), PaddingRight = U(0, 4), PaddingTop = U(0, 2), PaddingBottom = U(0, 6) }
		)
		layout.step()
		expect(root.AbsoluteSize):toEqual(V(54, 37))
	end)

	it("intrinsic axes preserve fixed axes and size nested columns bottom up", function()
		local env = fixture()
		local root = box(env, nil, 120, 12, { AutomaticSize = "Y" })
		mk(env, "UIListLayout", root)
		local inner = box(env, root, 0, 0, { AutomaticSize = "XY" })
		mk(env, "UIListLayout", inner, { FillDirection = "Horizontal", Padding = U(0, 4) })
		box(env, inner, 20, 30)
		box(env, inner, 40, 10)
		ctrl(env, root).step()
		expect({ inner.AbsoluteSize, root.AbsoluteSize }):toEqual { V(64, 30), V(120, 30) }
	end)

	it("unsupported mechanisms fail before publishing geometry", function()
		local env = fixture()
		local root = box(env, nil, 200, 100)
		mk(env, "TextLabel", root, { AutomaticSize = "XY" })
		local ok, msg = pcall(ctrl(env, root).step)
		expect({ ok, env.propertyOf(root, "AbsoluteSize") == nil }):toEqual { false, true }
		expect(tostring(msg)):toContain "unsupported_ui_layout"
		expect(tostring(msg)):toContain "AutomaticSize"
	end)

	it("supplied optional-property reader failures stop geometry publication", function()
		local env = fixture()
		local root = box(env, nil, 200, 100)
		local layout = ctrl(env, root, {
			read = function(o, p)
				if p == "Rotation" then
					error("supplied reader failed", 0)
				end
				return env.propertyOf(o, p)
			end,
		})
		expect(layout.step):toThrow "supplied reader failed"
		expect(env.propertyOf(root, "AbsoluteSize")):toBe(nil)
	end)

	it("rejects world-space LayerCollectors before publishing any root geometry", function()
		for _, className in { "BillboardGui", "SurfaceGui" } do
			local env = fixture()
			env.defineClass("LayerCollector", { super = "Instance", creatable = false })
			env.defineClass("SurfaceGuiBase", { super = "LayerCollector", creatable = false })
			env.defineClass(
				className,
				{ super = if className == "SurfaceGui" then "SurfaceGuiBase" else "LayerCollector" }
			)
			local screen, world = box(env, nil, 200, 100), env.createInstance(className)
			local child = mk(env, "Frame", world, { Size = S(1, 1) })
			local ok, msg = pcall(ctrl(env, screen, { roots = { screen, world } }).step)
			expect({ ok, env.propertyOf(screen, "AbsoluteSize") == nil, env.propertyOf(child, "AbsoluteSize") == nil }):toEqual {
				false,
				true,
				true,
			}
			expect(tostring(msg)):toContain "unsupported_ui_layout"
			expect(tostring(msg)):toContain(className)
		end
	end)

	it("sizes an automatic list parent from its ancestor as Studio 0.744 does", function()
		local env = fixture()
		local root = box(env, nil, 400, 300)
		local auto = box(env, root, 200, 120, { AutomaticSize = "XY" })
		mk(env, "UIListLayout", auto, { FillDirection = "Horizontal" })
		local child = mk(env, "Frame", auto, { Size = U2(1, -4, 0, 40) })
		ctrl(env, root).step()
		expect({ env.propertyOf(auto, "AbsoluteSize"), env.propertyOf(child, "AbsoluteSize") }):toEqual {
			V(396, 120),
			V(392, 40),
		}
	end)

	it("automatic lists discard relative bounds from an earlier free layout", function()
		local env = fixture()
		local root = box(env, nil, 400, 300)
		local auto = box(env, root, 0, 0, { AutomaticSize = "X" })
		local fixed, child = box(env, auto, 100, 20), mk(env, "Frame", auto, { Size = U2(0.5, 0, 0, 20) })
		local layout = ctrl(env, root)
		layout.step()
		expect({ auto.AbsoluteSize, child.AbsoluteSize }):toEqual { V(100, 0), V(50, 20) }
		fixed:Destroy()
		child.Size = O(20, 20)
		mk(env, "UIListLayout", auto, { FillDirection = "Horizontal", HorizontalAlignment = "Center" })
		layout.step()
		expect({ auto.AbsoluteSize, child.AbsolutePosition }):toEqual { V(20, 0), V0 }
	end)

	it("centres a child in a padded automatic parent as Studio 0.744 does", function()
		local env = fixture()
		local root = box(env, nil, 400, 300)
		local auto = box(env, root, 200, 120, { AutomaticSize = "XY" })
		mk(env, "UIPadding", auto, { PaddingLeft = U(0, 6) })
		local child = box(env, auto, 20, 10, { Position = S(0.5, 0.5), AnchorPoint = V(0.5, 0.5) })
		ctrl(env, root).step()
		expect({
			env.propertyOf(auto, "AbsoluteSize"),
			env.propertyOf(child, "AbsoluteSize"),
			env.propertyOf(child, "AbsolutePosition"),
		}):toEqual {
			V(200, 120),
			V(20, 10),
			V(93, 55),
		}
	end)

	it("sizes a self-relative automatic child as Studio 0.744 does", function()
		local env = fixture()
		local root = box(env, nil, 200, 100)
		local auto = mk(env, "Frame", root, { AutomaticSize = "XY" })
		local child = mk(env, "Frame", auto, { Size = U2(1, 1, 1, 1) })
		ctrl(env, root).step()
		expect({ env.propertyOf(auto, "AbsoluteSize"), env.propertyOf(child, "AbsoluteSize") }):toEqual {
			V(2, 2),
			V(2, 2),
		}
	end)

	it("a write inside one branch updates that branch and keeps its unchanged sibling", function()
		local env = fixture()
		local root = box(env, nil, 200, 100)
		local left = mk(env, "Frame", root, { Size = S(0.5, 1) })
		local right = mk(env, "Frame", root, { Size = S(0.5, 1), Position = S(0.5, 0) })
		local inner, other =
			mk(env, "Frame", left, { Size = S(0.5, 0.5) }), mk(env, "Frame", right, { Size = S(0.25, 0.25) })
		local layout = ctrl(env, root)
		layout.step()
		expect({ inner.AbsoluteSize, other.AbsoluteSize }):toEqual { V(50, 50), V(25, 25) }
		inner.Size = S(1, 0.25)
		layout.step()
		expect({ inner.AbsoluteSize, other.AbsoluteSize, other.AbsolutePosition }):toEqual {
			V(100, 25),
			V(25, 25),
			V(100, 0),
		}
	end)

	it("an automatic parent grows when a descendant grows", function()
		local env = fixture()
		local root = box(env, nil, 400, 400)
		local holder = box(env, root, 0, 0, { AutomaticSize = "XY" })
		local middle = box(env, holder, 0, 0, { AutomaticSize = "XY" })
		local leaf = box(env, middle, 30, 20)
		local layout = ctrl(env, root)
		layout.step()
		expect(holder.AbsoluteSize):toEqual(V(30, 20))
		leaf.Size = O(60, 45)
		layout.step()
		expect(holder.AbsoluteSize):toEqual(V(60, 45))
	end)

	it("a reparented subtree takes its new parent's geometry", function()
		local env = fixture()
		local root = box(env, nil, 400, 200)
		local small, large = box(env, root, 100, 100), box(env, root, 200, 200, { Position = O(200, 0) })
		local moving = mk(env, "Frame", small, { Size = S(0.5, 0.5) })
		local layout = ctrl(env, root)
		layout.step()
		expect(moving.AbsoluteSize):toEqual(V(50, 50))
		moving.Parent = large
		layout.step()
		expect({ moving.AbsoluteSize, moving.AbsolutePosition }):toEqual { V(100, 100), V(200, 0) }
	end)
end)

return nil
