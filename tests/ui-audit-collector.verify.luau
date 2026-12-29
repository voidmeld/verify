--!strict

local Test = require "./harness"
local F = require "./lib/ui-fixture"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Audit, Collect = require "../src/roblox/ui-audit", require "../src/roblox/ui-audit-collect"
type Fake = F.Fake
local paths, I, G = F.auditPaths, F.auditInst, F.auditGui

local function v2(x: number, y: number): Fake
	return { X = x, Y = y }
end

local function c3(r: number, g: number, b: number): Fake
	return { R = r, G = g, B = b }
end

local function ud(s: number, o: number): Fake
	return { Scale = s, Offset = o }
end

describe("ui audit collector", function()
	it("collects styled paint, typography and nested group transparency", function()
		local styled = I(
			"TextLabel",
			"Styled",
			G(
				30,
				30,
				100,
				30,
				{ Text = "Coins", TextSize = 8, TextColor3 = c3(0, 0, 0), TextBounds = v2(40, 18), TextFits = true }
			)
		)
		styled.GetStyled = function(_self: unknown, key: string): unknown
			if key == "TextSize" then
				return 18
			elseif key == "TextColor3" then
				return c3(1, 1, 1)
			end
			error "unstyled"
		end
		local game: Fake = {}
		local c1 = Collect.collect { roots = { I("ScreenGui", "Gui", G(0, 0, 800, 400), { styled }) }, game = game }
		expect({ assert(c1.elements[1].text).size, assert(c1.elements[1].text).color.r }):toEqual { 18, 1 }
		local text = I("TextLabel", "Text", G(0, 0, 100, 30, { Text = "Text" }))
		local nested = I("CanvasGroup", "Nested", G(0, 0, 100, 30, { GroupTransparency = 0 }), { text })
		nested.GetStyled = function(_self: unknown, key: string): unknown
			assert(key == "GroupTransparency")
			return 0.5
		end
		local root = I("CanvasGroup", "Root", G(0, 0, 100, 30, { GroupTransparency = 0.5 }), { nested })
		local ancestor = I("CanvasGroup", "Ancestor", G(0, 0, 100, 30, { GroupTransparency = 0.5 }), { root })
		local c2 = Collect.collect { roots = { root }, game = game }
		expect({
			ancestor.Name,
			c2.roots[1].opacity,
			c2.elements[1].groupTransparency,
			c2.elements[2].opacity,
			Audit.decode(c2).elements[2].opacity,
		}):toEqual { "Ancestor", 0.25, 0.5, 0.125, 0.125 }
	end)

	it("dumps an injected instance tree with screen-space geometry", function()
		local other = I("TextButton", "Other", G(300, 60, 60, 48, { Selectable = true, AutoButtonColor = true }))
		local primary = I(
			"TextButton",
			"Primary",
			G(120, 60, 100, 48, {
				Selectable = true,
				Active = true,
				AutoButtonColor = false,
				Text = "Buy",
				ContentText = "Buy",
				TextSize = 18,
				TextBounds = v2(30, 18),
				TextFits = true,
				TextColor3 = c3(1, 1, 1),
				TextTransparency = 0,
				FontFace = { Family = F.fontUrl "Inter", Weight = { Value = 700 } },
				GuiState = { Name = "Idle" },
				NextSelectionRight = other,
				SelectionImageObject = I("Frame", "Invisible", G(0, 0, 10, 10, { BackgroundTransparency = 1 })),
			})
		)
		local scroller = I("ScrollingFrame", "List", G(100, 200, 200, 100, { AbsoluteWindowSize = v2(190, 100) }), {
			I("TextButton", "Inner", G(110, 300, 60, 48, { Selectable = true })),
		})
		local panel = I("Frame", "Panel", G(100, 50, 400, 300, { ClipsDescendants = true }), {
			I(
				"UIPadding",
				"Padding",
				{ PaddingLeft = ud(0, 8), PaddingTop = ud(0.1, 0), PaddingRight = ud(0, 8), PaddingBottom = ud(0, 0) }
			),
			I("UIListLayout", "Layout", { Padding = ud(0, 6), FillDirection = { Name = "Vertical" } }),
			primary,
			other,
			scroller,
		})
		local hidden = I(
			"Frame",
			"Hidden",
			G(0, 0, 50, 50, { Visible = false }),
			{ I("TextLabel", "Ghost", G(0, 0, 50, 20, { Text = "ghost" })) }
		)
		local folder = I("Folder", "Group", {}, { I("Frame", "Loose", G(600, 10, 40, 40)) })
		local screen = I(
			"ScreenGui",
			"Shop",
			G(0, -36, 800, 436, { Enabled = true, DisplayOrder = 3, ScreenInsets = { Name = "CoreUISafeInsets" } }),
			{ panel, hidden, folder }
		)
		local playerGui = I("PlayerGui", "PlayerGui", { SelectionImageObject = nil }, { screen })
		local player: Fake = {
			Name = "Player",
			FindFirstChildOfClass = function(_s: Fake, class: string): Fake?
				return if class == "PlayerGui" then playerGui else nil
			end,
		}
		local services: { [string]: Fake } = {
			GuiService = {
				SelectedObject = primary,
				GetGuiInset = function(_s: Fake): (Fake, Fake)
					return v2(0, 36), v2(0, 0)
				end,
			},
			Players = { LocalPlayer = player },
			Workspace = { CurrentCamera = { ViewportSize = v2(800, 436) } },
			StarterGui = I("Folder", "StarterGui", {}),
		}
		local collected = Collect.collect {
			game = {
				GetService = function(_s: Fake, name: string): Fake
					return services[name]
				end,
			},
			device = "tablet",
			input = { "touch", "gamepad" },
			safeAreaRoot = I("ScreenGui", "Probe", G(44, 0, 712, 400)),
			topbarSafeAreaRoot = I("ScreenGui", "TopbarProbe", G(164, -36, 636, 36)),
		}
		expect(collected.screen):toEqual {
			width = 800,
			height = 436,
			scale = 1,
			guiInset = { left = 0, top = 36, right = 0, bottom = 0 },
			safeArea = { x = 44, y = 36, width = 712, height = 400 },
			topbarSafeArea = { x = 164, y = 0, width = 636, height = 36 },
			input = { "touch", "gamepad" },
			device = "tablet",
		}
		local byPath: { [string]: Audit.Element } = {}
		for _, el in collected.elements do
			byPath[el.path] = el
		end
		local pe, pr = byPath["PlayerGui.Shop.Panel"], byPath["PlayerGui.Shop.Panel.Primary"]
		expect({
			#collected.roots,
			collected.roots[1].displayOrder,
			collected.roots[1].screenInsets,
			pe.rect,
			pe.padding,
			pe.layout,
		}):toEqual {
			1,
			3,
			"CoreUISafeInsets",
			{ x = 100, y = 86, width = 400, height = 300 },
			{ left = 8, top = 30, right = 8, bottom = 0 },
			{ kind = "list", padding = 6, direction = "Vertical" },
		}
		expect({
			pr.parent,
			pr.interactive,
			pr.selectable,
			pr.guiState,
			assert(pr.text).bold,
			assert(pr.focus).selectionImage,
			assert(pr.focus).autoButtonColor,
			pr.clip,
			pr.next,
		}):toEqual {
			pe.index,
			true,
			true,
			"Idle",
			true,
			"hidden",
			false,
			pe.rect,
			{
				{
					direction = "right",
					index = byPath["PlayerGui.Shop.Panel.Other"].index,
					path = "PlayerGui.Shop.Panel.Other",
				},
			},
		}
		expect({
			byPath["PlayerGui.Shop.Panel.List.Inner"].scrollClip,
			collected.selected,
			byPath["PlayerGui.Shop.Hidden.Ghost"].visible,
			byPath["PlayerGui.Shop.Group.Loose"].parent == nil,
			collected.instances,
		}):toEqual { { x = 100, y = 236, width = 190, height = 100 }, pr.index, false, true, 12 }
		local rep = Audit.analyze(Audit.decode(collected))
		expect({ paths(rep, "focus-hidden"), rep.metrics.visible > 0 }):toEqual {
			{ "PlayerGui.Shop.Panel.Primary" },
			true,
		}
	end)
end)

return nil
