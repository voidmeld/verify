--!strict

local Test = require "./harness"
local Brief = require "./brief"
local F = require "./lib/ui-fixture"
local array, describe, it, expect = Brief.array, Test.describe, Test.it, Test.expect
local Environment = require "../src/roblox/environment"
local UI = require "../src/roblox/ui-fakes"
local create, invoke, set, mk = F.uiEnv, F.invoke, F.setProp, F.mk
local U, TI, E = F.U, F.TI, F.E
local LIN, BT = E.EasingStyle.Linear, "BackgroundTransparency"

local function setT(env: Environment.Environment, r: Environment.Instance, p: string, v: unknown)
	invoke(env, r, "SetPropertyTransition", p, v)
end

describe("explicit UI fakes", function()
	it("connects the original signal and rejects foreign or unregistered values", function()
		local env, received = create(), 0
		local sig: Environment.Signal<number> = env.newSignal()
		local conn = env.connect(sig, function(v: unknown)
			assert(type(v) == "number")
			received = v
		end)
		sig:Fire(7)
		conn:Disconnect()
		expect({
			received,
			env.connectionsOf(sig),
			(pcall(env.connect, create().newSignal(), function() end)),
			(pcall(env.connect, {}, function() end)),
		}):toEqual { 7, 0, false, false }
	end)

	it("GUI insets require an explicit provider and retain both current values", function()
		local env = create()
		UI.attach(env)
		local svc = env.createInstance "GuiService"
		expect((pcall(invoke, env, svc, "GetGuiInset"))):toBe(false)
		local tl, br = { X = 7, Y = 11 }, { X = 13, Y = 17 }
		UI.attach(env, {
			methods = {
				["GuiService.GetGuiInset"] = function(): (unknown, unknown)
					return tl, br
				end,
			},
		})
		local m = env.method(svc, "GetGuiInset")
		local a, b = m(svc)
		expect({ a == tl, b == br }):toEqual { true, true }
		tl, br = { X = 19, Y = 23 }, { X = 29, Y = 31 }
		a, b = m(svc)
		expect({ a == tl, b == br }):toEqual { true, true }
	end)

	it("scroll velocity resets without moving the canvas because the double has no momentum", function()
		local env = create()
		UI.attach(env)
		local frame, pos = env.createInstance "ScrollingFrame", { X = 0, Y = 40 }
		frame.CanvasPosition = pos
		expect({ (pcall(invoke, env, frame, "ResetScrollVelocity")), frame.CanvasPosition == pos }):toEqual { true, true }
	end)

	it("focus transfers and destruction cleans connections", function()
		local env = create()
		local ctrl = UI.attach(env)
		local a, b = env.createInstance("TextBox", { Text = "before" }), env.createInstance "TextBox"
		invoke(env, a, "CaptureFocus")
		expect({ a.Text, invoke(env, a, "IsFocused") }):toEqual { "", true }
		invoke(env, b, "CaptureFocus")
		expect({ invoke(env, a, "IsFocused"), ctrl.focused() == b }):toEqual { false, true }
		b:Destroy()
		ctrl.close()
		expect({ ctrl.focused() == nil, env.liveConnections() }):toEqual { true, 0 }
	end)

	it("hidden ancestor rejects focus and selection before mutation", function()
		local env = create()
		UI.attach(env)
		local panel = env.createInstance("Frame", { Visible = false })
		local box, svc = mk(env, "TextBox", panel), env.createInstance "GuiService"
		expect({
			(pcall(invoke, env, box, "CaptureFocus")),
			(pcall(function()
				svc.SelectedObject = box
			end)),
			svc.SelectedObject == nil,
		}):toEqual { false, false, true }
		panel.Visible = true
		svc.SelectedObject = box
		expect(svc.SelectedObject == box):toBe(true)
	end)

	it("measurement requires an explicit provider", function()
		local env = create()
		UI.attach(env)
		local svc = env.createInstance "TextService"
		expect((pcall(invoke, env, svc, "GetTextSize", "x", 12))):toBe(false)
		UI.attach(env, {
			measureText = function(text: string, size: number): unknown
				return #text * size
			end,
		})
		expect(invoke(env, svc, "GetTextSize", "abc", 12)):toBe(36)
	end)

	it("style property and transition maps are copied", function()
		local env = create()
		UI.attach(env)
		local rule, vals: { [string]: unknown } = env.createInstance "StyleRule", { TextSize = 16 }
		invoke(env, rule, "SetProperties", vals)
		vals.TextSize = 30
		expect(invoke(env, rule, "GetProperty", "TextSize")):toBe(16)
		local read = invoke(env, rule, "GetProperties")
		assert(type(read) == "table")
		table.clear(read)
		expect(invoke(env, rule, "GetProperty", "TextSize")):toBe(16)
		set(env, rule, "TextSize", nil)
		setT(env, rule, "TextSize", "injected")
		expect({
			invoke(env, rule, "GetProperty", "TextSize") == nil,
			Environment.read(invoke(env, rule, "GetPropertyTransitions"), "TextSize"),
		}):toEqual { true, "injected" }
	end)

	it("fires StyledPropertiesChanged on GuiObjects when a read styled property changes", function()
		local env = create()
		local ui = UI.attach(env)
		local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
		local lbl = mk(env, "Frame", root)
		local pad = mk(env, "UIPadding", lbl)
		local rule, inset =
			mk(env, "StyleRule", sheet, { Selector = "Frame" }), mk(env, "StyleRule", sheet, { Selector = "UIPadding" })
		set(env, rule, BT, 0.25)
		set(env, inset, "PaddingLeft", U(0, 4))
		mk(env, "StyleLink", root, { StyleSheet = sheet })
		local lf, pf = 0, 0
		lbl.StyledPropertiesChanged:Connect(function()
			lf += 1
		end)
		pad.StyledPropertiesChanged:Connect(function()
			pf += 1
		end)
		expect({ ui.styled(lbl, BT), ui.styled(pad, "PaddingLeft") }):toEqual { 0.25, U(0, 4) }
		ui.step()
		expect(lf):toBe(0)
		set(env, rule, BT, 0.5)
		ui.step()
		expect({ lf, pf }):toEqual { 1, 0 }
		set(env, inset, "PaddingLeft", U(0, 12))
		ui.step()
		ui.step()
		expect({ lf, pf }):toEqual { 1, 0 }
	end)

	it("unstyled reads add no connections and still notice a later StyleLink", function()
		local env = create()
		local ui = UI.attach(env)
		local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
		local frame, rule = mk(env, "Frame", root), mk(env, "StyleRule", sheet, { Selector = "Frame" })
		set(env, rule, BT, 0.25)
		local fires = 0
		frame.StyledPropertiesChanged:Connect(function()
			fires += 1
		end)
		local conns = env.liveConnections()
		expect(ui.styled(frame, BT)):toBe(0)
		ui.step()
		expect(env.liveConnections()):toBe(conns)
		mk(env, "StyleLink", root, { StyleSheet = sheet })
		ui.step()
		expect({ fires, ui.styled(frame, BT) }):toEqual { 1, 0.25 }
	end)

	it("native flat style cascade retains raw overrides and effective notifications", function()
		local env = create()
		local ui = UI.attach(env)
		local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
		local frame = mk(env, "Frame", root)
		sheet:SetAttribute("Alpha", 0.6)
		sheet:SetAttribute("Alias", "$Alpha")
		local rule = mk(env, "StyleRule", sheet, { Selector = "Frame", Priority = 10 })
		set(env, rule, BT, "$Alias")
		local fired = 0
		env.connect(invoke(env, frame, "GetStyledPropertyChangedSignal", BT), function()
			fired += 1
		end)
		frame.BackgroundTransparency = 0.3
		ui.step()
		expect(fired):toBe(0)
		local link = mk(env, "StyleLink", root, { StyleSheet = sheet })
		ui.step()
		expect({ fired, ui.styled(frame, BT) }):toEqual { 1, 0.3 }
		frame:ResetPropertyToDefault(BT)
		ui.step()
		expect({ ui.styled(frame, BT), fired }):toEqual { 0.6, 1 }
		frame.BackgroundTransparency = 0.7
		sheet:SetAttribute("Alpha", 0.2)
		ui.step()
		expect({ fired, ui.styled(frame, BT) }):toEqual { 2, 0.7 }
		frame.BackgroundTransparency = 0
		expect({ frame:IsPropertyModified(BT), ui.styled(frame, BT) }):toEqual { false, 0.2 }
		local hot = mk(env, "StyleRule", sheet, { Selector = ".Hot", Priority = 20 })
		set(env, hot, BT, 0.8)
		frame:AddTag "Hot"
		local nested, nLink = env.createInstance "StyleSheet", mk(env, "StyleLink", frame)
		expect(ui.styled(frame, BT)):toBe(0.8)
		nLink.StyleSheet = nested
		expect(ui.styled(frame, BT)):toBe(0)
		link:Destroy()
		nLink:Destroy()
		mk(env, "StyleLink", root, { StyleSheet = sheet })
		ui.step()
		setT(env, hot, BT, TI(0.2, LIN))
		set(env, hot, BT, 0.4)
		frame.BackgroundTransparency = 0.7
		ui.step()
		local before = fired
		env.step(0.1)
		ui.step()
		expect({ fired, ui.styled(frame, BT) }):toEqual { before + 1, 0.7 }
		ui.close()
		expect(env.liveConnections()):toBe(0)
	end)

	it("native selector lists match independently and validate every branch", function()
		local env = create()
		local ui = UI.attach(env)
		local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
		local frame, other = mk(env, "Frame", root), mk(env, "TextLabel", root)
		frame:AddTag "Hot"
		mk(env, "StyleLink", root, { StyleSheet = sheet })
		local rule = mk(env, "StyleRule", sheet, { Selector = "Frame, TextLabel", Priority = 10 })
		local higher = mk(env, "StyleRule", sheet, { Selector = ".Hot", Priority = 20 })
		set(env, rule, BT, 0.6)
		set(env, higher, BT, 0.8)
		expect({ ui.styled(frame, BT), ui.styled(other, BT) }):toEqual { 0.8, 0.6 }
		rule.Selector = "  .Missing , .Hot  "
		expect({ ui.styled(frame, BT), ui.styled(other, BT) }):toEqual { 0.8, 0 }
		higher:Destroy()
		rule.Selector = "Frame, .Hot, Frame"
		expect(ui.styled(frame, BT)):toBe(0.6)
		rule.Selector = ".Missing, TextLabel"
		expect({ ui.styled(frame, BT), ui.styled(other, BT) }):toEqual { 0, 0.6 }
		for _, sel in { "Frame,", ",Frame", "Frame,,TextLabel", "Frame, .Hot > > Frame", "Frame, .Hot:Hover" } do
			rule.Selector = sel
			expect((pcall(ui.styled, frame, BT))):toBe(false)
		end
	end)

	it("unsupported selectors only block properties that their rules can affect", function()
		local env = create()
		local ui = UI.attach(env)
		local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
		local frame = mk(env, "Frame", root)
		mk(env, "StyleLink", root, { StyleSheet = sheet })
		local rule = mk(env, "StyleRule", sheet, { Selector = ".Card::UICorner" })
		set(env, rule, "CornerRadius", "unmodeled")
		local fired = 0
		env.connect(invoke(env, frame, "GetStyledPropertyChangedSignal", BT), function()
			fired += 1
		end)
		ui.step()
		expect({ ui.styled(frame, BT), fired }):toEqual { 0, 0 }
		set(env, rule, BT, 0.5)
		expect(ui.styled(frame, BT)):toBe(0)
		set(env, rule, BT, nil)
		local child = mk(env, "StyleRule", rule, { Selector = "Frame" })
		set(env, child, BT, 0.5)
		expect((pcall(ui.styled, frame, BT))):toBe(false)
		set(env, child, BT, nil)
		expect(ui.styled(frame, BT)):toBe(0)
		ui.close()
		expect(env.liveConnections()):toBe(0)
	end)

	it("unsupported styling fails before exposing raw fallback", function()
		local env = create()
		local ui = UI.attach(env)
		local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
		local frame = mk(env, "Frame", root)
		mk(env, "StyleLink", root, { StyleSheet = sheet })
		local rule = mk(env, "StyleRule", sheet, { Selector = "Frame:hover" })
		set(env, rule, BT, 0.5)
		expect((pcall(ui.styled, frame, BT))):toBe(false)
		rule.Selector = "Frame"
		setT(env, rule, BT, { Time = 1 })
		local ok, detail = pcall(ui.styled, frame, BT)
		expect({ ok, string.find(tostring(detail), "transition requires TweenInfo", 1, true) ~= nil }):toEqual {
			false,
			true,
		}
		setT(env, rule, BT, TI(0))
		expect(ui.styled(frame, BT)):toBe(0.5)
		invoke(env, sheet, "SetDerives", { env.createInstance "StyleSheet" })
		expect((pcall(ui.styled, frame, BT))):toBe(false)
	end)

	it("release emits submission state and media records explicit playback state", function()
		local env = create()
		local ctrl = UI.attach(env)
		local box, submitted = env.createInstance "TextBox", false
		local conn = env.event(box, "FocusLost"):Connect(function(v: unknown)
			assert(type(v) == "boolean")
			submitted = v
		end)
		invoke(env, box, "CaptureFocus")
		invoke(env, box, "ReleaseFocus", true)
		conn:Disconnect()
		local video = env.createInstance "VideoFrame"
		invoke(env, video, "Play")
		local playing = video.Playing
		invoke(env, video, "Pause")
		expect({ submitted, ctrl.focused() == nil, playing, video.Playing, env.liveConnections() }):toEqual {
			true,
			true,
			true,
			false,
			0,
		}
	end)

	it("style derivations copy lists and reject unrelated objects", function()
		local env = create()
		UI.attach(env)
		local sheet, base = env.createInstance "StyleSheet", env.createInstance "StyleSheet"
		local vals = { base }
		invoke(env, sheet, "SetDerives", vals)
		table.clear(vals)
		local read = invoke(env, sheet, "GetDerives")
		expect(array(read)[1] == base):toBe(true)
		assert(type(read) == "table")
		table.clear(read)
		expect({
			#array(invoke(env, sheet, "GetDerives")),
			(pcall(invoke, env, sheet, "SetDerives", { env.createInstance "Folder" })),
		}):toEqual { 1, false }
	end)

	it("path storage copies arrays and instant page jumps emit state changes", function()
		local env = create()
		UI.attach(env)
		local path, vals: { unknown } = env.createInstance "Path2D", { "explicit-point" }
		invoke(env, path, "SetControlPoints", vals)
		table.clear(vals)
		expect(array(invoke(env, path, "GetControlPoints"))[1]):toBe "explicit-point"
		local box = env.createInstance "Frame"
		local layout, page, entered = mk(env, "UIPageLayout", box), mk(env, "Frame", box), false
		local conn = env.event(layout, "PageEnter"):Connect(function(v: unknown)
			entered = v == page
		end)
		invoke(env, layout, "JumpTo", page)
		page.Visible = false
		expect({ layout.CurrentPage == page, entered, (pcall(invoke, env, layout, "JumpTo", page)) }):toEqual {
			true,
			true,
			false,
		}
		conn:Disconnect()
	end)

	it("path and page refuse behavior until explicitly injected", function()
		local env = create()
		UI.attach(env)
		local path, page = env.createInstance "Path2D", env.createInstance "UIPageLayout"
		expect({ (pcall(invoke, env, path, "GetLength")), (pcall(invoke, env, page, "Next")) }):toEqual { false, false }
		env.fake("Path2D.GetLength", function(): number
			return 42
		end)
		expect(invoke(env, path, "GetLength")):toBe(42)
	end)
end)

return nil
