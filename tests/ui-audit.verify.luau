--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Audit = require "../src/roblox/ui-audit"
local Collect = require "../src/roblox/ui-audit-collect"

type Object = { [string]: unknown }
type Fake = { [string]: unknown, Parent: Fake? }

local WHITE, BLACK = { r = 1, g = 1, b = 1 }, { r = 0, g = 0, b = 0 }
local EMPTY_TEXT = { content = "", size = 18, bounds = { width = 0, height = 0 }, color = WHITE }

local function asString(value: unknown): string
	assert(type(value) == "string")
	return value
end

local function merge(base: Object, extra: Object?): Object
	if extra ~= nil then
		for key, item in extra do
			base[key] = item
		end
	end
	return base
end

local function rect(x: number, y: number, width: number, height: number): Object
	return { x = x, y = y, width = width, height = height }
end

local function textObj(content: string, size: number, width: number, color: Object?, extra: Object?): Object
	return merge({
		content = content,
		size = size,
		bounds = { width = width, height = size },
		fits = true,
		color = color or WHITE,
	}, extra)
end

local function button(index: number, x: number, y: number, extra: Object?): Object
	return merge({
		index = index,
		root = 1,
		class = "TextButton",
		path = "Gui.Button" .. index,
		rect = rect(x, y, 60, 48),
		visible = true,
		interactive = true,
		selectable = true,
		active = true,
		background = { color = BLACK, transparency = 0 },
		text = textObj("Go", 18, 20),
		focus = { selectionImage = "default", autoButtonColor = true },
	}, extra)
end

local function label(index: number, extra: Object?): Object
	return merge({
		index = index,
		root = 1,
		class = "TextLabel",
		path = "Gui.Label" .. index,
		rect = rect(100, 300, 200, 30),
		visible = true,
		background = { color = BLACK, transparency = 0 },
		text = textObj("Coins", 16, 50),
	}, extra)
end

local function box(index: number, class: string, extra: Object?): Object
	local item = label(index, merge({ class = class }, extra))
	item.text = nil
	return item
end

local function backdrop(index: number, extra: Object?): Object
	return button(
		index,
		0,
		0,
		merge({ rect = rect(0, 0, 800, 400), selectable = false, zIndex = 10, text = EMPTY_TEXT }, extra)
	)
end

local function dump(elements: { Object }, screen: Object?): Audit.Dump
	return Audit.decode {
		schemaVersion = 1,
		screen = merge({ width = 800, height = 400, scale = 1, input = { "touch", "gamepad" } }, screen),
		roots = {
			{
				index = 1,
				class = "ScreenGui",
				path = "Gui",
				enabled = true,
				world = false,
				rect = rect(0, 0, 800, 400),
			},
			{
				index = 2,
				class = "ScreenGui",
				path = "Overlay",
				enabled = true,
				world = false,
				rect = rect(0, 0, 800, 400),
			},
		},
		elements = elements,
		instances = #elements + 2,
	}
end

local function analyze(elements: { Object }, screen: Object?, options: Audit.Options?): Audit.Report
	return Audit.analyze(dump(elements, screen), options)
end

local function count(report: Audit.Report, rule: string): number
	local summary = report.rules[rule]
	return if summary ~= nil then summary.count else 0
end

local function paths(report: Audit.Report, rule: string): { string }
	local result: { string } = {}
	for _, violation in report.violations do
		if violation.rule == rule then
			table.insert(result, violation.path)
		end
	end
	table.sort(result)
	return result
end

local function dirLinks(index: number, path: string?): { Object }
	local list: { Object } = {}
	for _, direction in { "up", "down", "left", "right" } do
		local link: Object = { direction = direction, index = index, path = path or ("Gui.Node" .. index) }
		table.insert(list, link)
	end
	return list
end

local HIERARCHY: { [string]: { string } } = {
	ScreenGui = { "ScreenGui", "LayerCollector", "GuiBase2d", "Instance" },
	Frame = { "Frame", "GuiObject", "GuiBase2d", "Instance" },
	CanvasGroup = { "CanvasGroup", "GuiObject", "GuiBase2d", "Instance" },
	TextLabel = { "TextLabel", "GuiObject", "GuiBase2d", "Instance" },
	TextButton = { "TextButton", "GuiButton", "GuiObject", "GuiBase2d", "Instance" },
	ScrollingFrame = { "ScrollingFrame", "GuiObject", "GuiBase2d", "Instance" },
	UIPadding = { "UIPadding", "UIComponent", "Instance" },
	UIListLayout = { "UIListLayout", "UIGridStyleLayout", "UILayout", "UIComponent", "Instance" },
	UIStroke = { "UIStroke", "UIComponent", "Instance" },
	Folder = { "Folder", "Instance" },
	PlayerGui = { "PlayerGui", "BasePlayerGui", "Instance" },
}

local function instance(class: string, name: string, properties: Fake, children: { Fake }?): Fake
	local object: Fake = { ClassName = class, Name = name }
	for key, value in properties do
		object[key] = value
	end
	local list: { Fake } = children or {}
	for _, child in list do
		child.Parent = object
	end
	object.IsA = function(_self: Fake, query: string): boolean
		return table.find(HIERARCHY[class], query) ~= nil
	end
	object.GetChildren = function(_self: Fake): { Fake }
		return table.clone(list)
	end
	object.GetFullName = function(self: Fake): string
		local names: { string }, cursor: Fake? = {}, self
		while cursor ~= nil do
			table.insert(names, 1, asString(cursor.Name))
			cursor = cursor.Parent
		end
		return table.concat(names, ".")
	end
	object.FindFirstChildOfClass = function(_self: Fake, query: string): Fake?
		for _, child in list do
			if child.ClassName == query then
				return child
			end
		end
		return nil
	end
	return object
end

local function vector(x: number, y: number): Fake
	return { X = x, Y = y }
end

local function color(r: number, g: number, b: number): Fake
	return { R = r, G = g, B = b }
end

local function udim(scale: number, offset: number): Fake
	return { Scale = scale, Offset = offset }
end

local function gui(x: number, y: number, width: number, height: number, extra: Object?): Fake
	local value: Fake = {
		AbsolutePosition = vector(x, y),
		AbsoluteSize = vector(width, height),
		Visible = true,
		BackgroundColor3 = color(0, 0, 0),
		BackgroundTransparency = 0,
		ZIndex = 1,
	}
	if extra ~= nil then
		for key, item in extra do
			value[key] = item
		end
	end
	return value
end

describe("ui audit analyzer", function()
	it("handles nested CanvasGroup opacity, flattening, full fade and invalid opacity evidence", function()
		local outer = box(1, "CanvasGroup", { groupTransparency = 0.5 })
		local inner = box(2, "CanvasGroup", { parent = 1, groupTransparency = 0.5 })
		local text = label(3, { parent = 2 })
		local value = dump { outer, inner, text }
		assert(value.elements[1].opacity == 0.5 and value.elements[3].opacity == 0.25)
		local report = Audit.analyze(value)
		assert(count(report, "contrast-low") == 1 and report.metrics.contrastUnknown == 0)
		inner.groupTransparency, outer.groupTransparency = 0, 0
		expect(count(analyze { outer, inner, text }, "contrast-low")):toBe(0)

		local flat = analyze {
			box(1, "CanvasGroup", { groupTransparency = 0.5, background = { color = WHITE, transparency = 0 } }),
			label(2, { parent = 1 }),
		}
		assert(count(flat, "contrast-low") == 0 and flat.metrics.contrastUnknown == 1)

		local faded = analyze {
			box(1, "CanvasGroup", { groupTransparency = 1 }),
			button(2, 100, 300, { parent = 1 }),
			label(3, { parent = 1, rect = rect(100, 300, 1, 1) }),
		}
		assert(faded.metrics.texts == 0 and faded.metrics.interactive == 1)
		assert(
			count(faded, "text-truncated") == 0
				and count(faded, "text-overlap") == 0
				and count(faded, "contrast-low") == 0
		)

		for _, extra in
			{ { opacity = 0.5 }, { groupTransparency = 0.5 }, { class = "CanvasGroup", groupTransparency = 2 } }
		do
			expect((pcall(dump, { label(1, extra) }, nil))):toBe(false)
		end

		local sib = analyze {
			box(1, "Frame"),
			box(2, "CanvasGroup", { parent = 1, groupTransparency = 1 }),
			label(3, { parent = 1, background = { color = BLACK, transparency = 1 } }),
		}
		assert(count(sib, "contrast-low") == 0 and sib.metrics.contrastUnknown == 0)
	end)

	it("reports named failure attributes and compares paint order across ZIndexBehavior and roots", function()
		local value = dump {}
		value.failures = { { path = "Gui.Shop", attribute = "Failure", message = "the grid needs a horizontal list" } }
		local report = Audit.analyze(value)
		expect(paths(report, "control-failed")):toEqual { "Gui.Shop" }
		expect(report.violations[1].detail):toBe "Failure: the grid needs a horizontal list"
		expect(count(analyze {}, "control-failed")):toBe(0)

		local scene = dump {
			label(1, { class = "Frame", zIndex = 1, order = 1 }),
			label(2, { parent = 1, zIndex = 50, order = 2 }),
			label(3, { class = "Frame", zIndex = 100, order = 3 }),
			label(4, { parent = 3, zIndex = 1, order = 4 }),
		}
		local left, right = scene.elements[4], scene.elements[2]
		scene.roots[1].zIndexBehavior = "Sibling"
		assert(Audit.isAbove(scene, left, right) and not Audit.isAbove(scene, right, left))
		assert(not Audit.isAbove(scene, left, scene.elements[3]) and not Audit.isAbove(scene, left, left))
		scene.elements[3].zIndex = 1
		expect(Audit.isAbove(scene, left, right)):toBe(true)
		scene.elements[3].order = 0
		expect(Audit.isAbove(scene, left, right)):toBe(false)
		scene.roots[1].zIndexBehavior = "Global"
		expect(Audit.isAbove(scene, left, right)):toBe(false)
		left.zIndex = right.zIndex
		expect(Audit.isAbove(scene, left, right)):toBe(true)
		left.order = right.order
		expect(Audit.isAbove(scene, left, right)):toBe(false)
		left.root = 2
		scene.roots[2].displayOrder = 2
		expect(Audit.isAbove(scene, left, right)):toBe(true)
		scene.roots[2].displayOrder = -1
		expect(Audit.isAbove(scene, left, right)):toBe(false)
		scene.roots[2].displayOrder = scene.roots[1].displayOrder
		expect(Audit.isAbove(scene, left, right)):toBe(false)
	end)

	it("skips invisible ink and world surfaces, and reports text intersections accurately", function()
		expect(
			count(
				analyze { label(1, { text = textObj("Reserve", 16, 50, BLACK, { transparency = 0 }) }) },
				"contrast-low"
			)
		):toBe(1)
		expect(
			count(
				analyze { label(1, { text = textObj("Reserve", 16, 50, BLACK, { transparency = 1 }) }) },
				"contrast-low"
			)
		):toBe(0)

		local a = label(1, { rect = rect(100, 100, 200, 30) })
		local b = label(2, { rect = rect(120, 100, 200, 30), root = 2 })
		local scene = dump { a, b }
		expect(count(Audit.analyze(scene), "text-overlap")):toBe(1)
		scene.roots[2].world = true
		expect(count(Audit.analyze(scene), "text-overlap")):toBe(0)

		b.root = 1
		expect(count(analyze { a, b }, "text-overlap")):toBe(1)
		b.rect = rect(180, 100, 200, 30)
		expect(count(analyze { a, b }, "text-overlap")):toBe(0)
		local target = button(2, 190, 100)
		expect(count(analyze { a, target }, "text-overlap")):toBe(1)
		target.parent = 1
		expect(count(analyze { a, target }, "text-overlap")):toBe(0)
		target.parent, target.background, target.text = nil, { color = BLACK, transparency = 1 }, EMPTY_TEXT
		expect(count(analyze { a, target }, "text-overlap")):toBe(0)
	end)

	it("tracks backdrops, ancestor interactivity, inset viewports, nested groups and modal dismiss targets", function()
		local target, scrim = button(1, 100, 100), backdrop(2)
		expect(count(analyze { target, scrim }, "action-covered")):toBe(1)
		target.interactable, target.selectable = false, false
		expect(count(analyze { target, scrim }, "action-covered")):toBe(0)

		local evidence = dump {
			button(1, 100, 100),
			box(2, "Frame", {
				path = "Gui.Modal",
				rect = rect(0, 0, 800, 400),
				background = { color = BLACK, transparency = 1 },
				interactable = false,
				zIndex = 10,
			}),
			box(3, "Frame", {
				path = "Gui.Modal.Group",
				parent = 2,
				rect = rect(0, 0, 800, 400),
				background = { color = BLACK, transparency = 1 },
				interactable = true,
			}),
			backdrop(4, { parent = 3, interactable = true, zIndex = nil }),
		}
		assert(
			count(Audit.analyze(evidence), "action-covered") == 0
				and evidence.elements[2].interactable == false
				and evidence.elements[4].interactable == true
		)
		evidence.elements[2].interactable = true
		expect(count(Audit.analyze(evidence), "action-covered")):toBe(1)
		evidence.elements[2].interactable = false
		local sibling = dump { button(1, 100, 100), backdrop(2, { zIndex = 20 }) }
		table.insert(evidence.elements, sibling.elements[2])
		evidence.elements[5].index = 5
		expect(count(Audit.analyze(evidence), "action-covered")):toBe(1)

		local anc = dump {
			box(1, "Frame", { interactable = false }),
			button(2, 100, 100, { parent = 1, text = textObj("Go", 18, 20, BLACK) }),
		}
		local inactive = Audit.analyze(anc)
		assert(inactive.metrics.selectable == 0 and count(inactive, "contrast-low") == 0)
		anc.elements[1].interactable = true
		local active = Audit.analyze(anc)
		assert(active.metrics.selectable == 1 and count(active, "contrast-low") == 1)

		local inset = rect(0, 58, 800, 342)
		local clipped =
			dump { button(1, 100, 100), backdrop(2, { clip = inset }), button(3, 100, 200, { zIndex = 11 }) }
		clipped.roots[1].rect = { x = 0, y = 58, width = 800, height = 342 }
		local cRep = Audit.analyze(clipped)
		assert(
			count(cRep, "action-covered") == 1
				and count(cRep, "gamepad-unreachable") == 0
				and count(cRep, "text-overlap") == 0
		)

		local nested = analyze {
			box(1, "TextLabel", { selectionGroup = true, stops = { "up", "down", "left", "right" } }),
			button(2, 100, 100, { parent = 1 }),
			label(3, { parent = 1, selectionGroup = true }),
			button(4, 100, 200, { parent = 3 }),
		}
		expect(count(nested, "gamepad-unreachable")):toBe(0)

		local modalScrim = backdrop(3)
		local modal = analyze({
			button(1, 100, 100),
			button(2, 130, 100),
			modalScrim,
			button(4, 10, 30, { zIndex = 11 }),
			button(5, 40, 30, { zIndex = 11 }),
		}, { safeArea = rect(20, 20, 760, 360) })
		assert(
			count(modal, "interactive-overlap") == 1
				and modal.metrics.interactive == 3
				and count(modal, "gamepad-unreachable") == 0
		)
		expect(paths(modal, "outside-safe-area")):toEqual { "Gui.Button4" }
		local blocked = analyze {
			button(1, 100, 100),
			button(2, 130, 100),
			modalScrim,
			button(4, 100, 100, { selectable = false, zIndex = 11 }),
		}
		expect(paths(blocked, "gamepad-unreachable")):toEqual { "Gui.Button4" }
		expect(blocked.metrics.selectable):toBe(0)
		modalScrim.selectable, modalScrim.index = true, 1
		expect(count(analyze({ modalScrim }, { safeArea = rect(20, 20, 760, 360) }), "outside-safe-area")):toBe(1)
	end)

	it("scores clean UI at 100 and detects truncation, clipping and scroll clips", function()
		local clean = analyze { button(1, 100, 100), button(2, 200, 100), label(3) }
		assert(
			clean.score == 100
				and #clean.violations == 0
				and clean.metrics.visible == 3
				and clean.metrics.interactive == 2
		)
		assert(clean.metrics.texts == 3 and clean.metrics.selectable == 2 and clean.metrics.reachable == 2)

		local fits = analyze {
			label(1, {
				path = "Gui.Rounded",
				rect = rect(100, 300, 28, 16),
				text = textObj("NEW", 16, 28, WHITE, { fits = false, truncate = "None" }),
			}),
			label(2, {
				path = "Gui.Ellipsis",
				rect = rect(100, 340, 60, 16),
				text = textObj("A long name", 16, 60, WHITE, { fits = false, truncate = "AtEnd" }),
			}),
		}
		expect(paths(fits, "text-truncated")):toEqual { "Gui.Ellipsis" }

		local clipped = analyze {
			label(1, { text = textObj("A long label", 16, 300, WHITE, { fits = false }) }),
			label(2, { clip = rect(100, 300, 100, 30), path = "Gui.Clipped" }),
			label(3, { scrollClip = rect(100, 300, 100, 30), path = "Gui.Scrolled" }),
			label(4, { path = "Gui.Scaled", text = textObj("Scaled", 40, 400, WHITE, { scaled = true }) }),
		}
		expect(paths(clipped, "text-truncated")):toEqual { "Gui.Label1" }
		expect(paths(clipped, "text-clipped")):toEqual { "Gui.Clipped" }
		assert(count(clipped, "text-overlap") == 6 and clipped.score == 68)

		local scroll = label(1, { clip = rect(100, 300, 100, 30), scrollClip = rect(100, 300, 90, 30) })
		expect(count(analyze { scroll }, "text-clipped")):toBe(0)
		scroll.clip = rect(100, 300, 80, 30)
		expect(count(analyze { scroll }, "text-clipped")):toBe(1)
	end)

	it("measures contrast against composited backgrounds and enforces safe area, size and overlap rules", function()
		local gray = { r = 0.5, g = 0.5, b = 0.5 }
		local mid = { r = 0.35, g = 0.35, b = 0.35 }
		local report = analyze {
			label(1, {
				path = "Gui.Low",
				background = { color = gray, transparency = 0 },
				text = textObj("Low", 16, 30, { r = 0.6, g = 0.6, b = 0.6 }),
			}),
			label(2, { path = "Gui.Large", text = textObj("Large", 30, 60, mid) }),
			label(3, { path = "Gui.Small", text = textObj("Small", 14, 40, mid) }),
			label(4, {
				path = "Gui.OverImage",
				background = { color = BLACK, transparency = 1 },
				image = { transparency = 0 },
			}),
			label(5, { path = "Gui.OverWorld", background = { color = BLACK, transparency = 0.5 } }),
			label(6, {
				path = "Gui.Disabled",
				interactive = true,
				interactable = false,
				text = textObj("Buy", 14, 30, { r = 0.2, g = 0.2, b = 0.2 }),
			}),
		}
		expect(paths(report, "contrast-low")):toEqual { "Gui.Low", "Gui.Small" }
		expect(report.metrics.contrastUnknown):toBe(2)
		expect(Audit.contrastRatio(WHITE, BLACK)):toBeCloseTo(21)

		local host = box(1, "Frame", { path = "Gui.Host", order = 1 })
		local fill = box(
			2,
			"Frame",
			{ path = "Gui.Host.Fill", parent = 1, order = 2, background = { color = WHITE, transparency = 0 } }
		)
		local over = label(3, {
			path = "Gui.Host.OverFill",
			parent = 1,
			order = 3,
			background = { color = BLACK, transparency = 1 },
			text = textObj("All", 14, 20, BLACK),
		})
		expect(count(analyze { host, fill, over }, "contrast-low")):toBe(0)
		over.index, over.order, over.path = 2, 2, "Gui.Host.Alone"
		expect(count(analyze { host, over }, "contrast-low")):toBe(1)

		local topbar = analyze({
			button(1, 700, 4, { path = "Gui.TopbarAction" }),
			button(2, 20, 4, { path = "Gui.OverCoreButtons" }),
			button(3, 300, 100, { path = "Gui.Content" }),
		}, { safeArea = rect(0, 58, 800, 342), topbarSafeArea = rect(164, 0, 636, 58) })
		expect(paths(topbar, "outside-safe-area")):toEqual { "Gui.OverCoreButtons" }
		expect(
			paths(
				analyze({ button(1, 700, 4, { path = "Gui.TopbarAction" }) }, { safeArea = rect(0, 58, 800, 342) }),
				"outside-safe-area"
			)
		):toEqual { "Gui.TopbarAction" }

		local geom = analyze({
			button(1, 780, 100, { path = "Gui.Edge" }),
			button(2, 100, 2, { path = "Gui.Notch" }),
			button(3, 300, 100, { path = "Gui.Tiny", rect = rect(300, 100, 30, 30) }),
			button(4, 500, 100, { path = "Gui.Under" }),
			button(5, 520, 110, { path = "Gui.Over" }),
			button(6, 520, 110, { path = "Overlay.Other", root = 2 }),
		}, { safeArea = rect(0, 30, 800, 370) })
		expect(paths(geom, "offscreen")):toEqual { "Gui.Edge" }
		expect(paths(geom, "outside-safe-area")):toEqual { "Gui.Notch" }
		expect(paths(geom, "touch-target-small")):toEqual { "Gui.Tiny" }
		expect(paths(geom, "interactive-overlap")):toEqual { "Gui.Over" }
		local layered = analyze {
			button(1, 0, 0, { path = "Gui.Scrim", rect = rect(0, 0, 800, 400) }),
			button(2, 300, 150, { path = "Gui.Close" }),
			button(3, 320, 160, { path = "Gui.Partial" }),
		}
		expect(paths(layered, "interactive-overlap")):toEqual { "Gui.Partial" }
		expect(count(analyze({ button(1, 100, 100) }, { scale = 2 }), "touch-target-small")):toBe(1)
		local mouse = analyze({ button(1, 100, 100, { rect = rect(100, 100, 20, 20) }) }, { input = { "mouse" } })
		assert(count(mouse, "touch-target-small") == 0 and count(mouse, "gamepad-unreachable") == 0)
	end)

	it("follows gamepad transit containers, selection links, stops, focus and press feedback", function()
		for _, class in { "Frame", "ScrollingFrame" } do
			local function check(extra: Object?): Audit.Report
				local container = merge({
					index = 2,
					root = 1,
					class = class,
					path = "Gui.Node2",
					rect = rect(200, 100, 60, 48),
					visible = true,
					interactive = false,
					selectable = true,
					interactable = true,
					next = dirLinks(3),
					background = { color = BLACK, transparency = 1 },
				}, extra)
				return analyze {
					button(1, 100, 100, { next = dirLinks(2) }),
					container,
					button(3, 300, 100, { next = dirLinks(1) }),
				}
			end
			local valid = check()
			assert(
				count(valid, "selection-link-broken") == 0
					and count(valid, "gamepad-unreachable") == 0
					and valid.metrics.selectable == 2
					and valid.metrics.reachable == 2
			)
			for _, invalid in { { selectable = false }, { visible = false }, { interactable = false } } do
				local blocked = check(invalid)
				expect(paths(blocked, "gamepad-unreachable")):toEqual { "Gui.Button3" }
				expect(count(blocked, "selection-link-broken")):toBe(4)
			end
		end

		local nav = analyze {
			button(1, 100, 100, { next = dirLinks(3, "Gui.Button3") }),
			button(2, 200, 100),
			button(3, 300, 100, { next = dirLinks(1, "Gui.Button1") }),
			button(4, 100, 250, { selectable = false, path = "Gui.Mouse" }),
			button(5, 400, 250, { next = { { direction = "left", path = "Hidden.Thing" } }, path = "Gui.Broken" }),
		}
		expect(paths(nav, "gamepad-unreachable")):toEqual { "Gui.Broken", "Gui.Button2", "Gui.Mouse" }
		expect(paths(nav, "selection-link-broken")):toEqual { "Gui.Broken" }
		expect(nav.metrics.reachable):toBe(2)

		local grouped = analyze {
			box(
				1,
				"Frame",
				{ path = "Gui.Group", rect = rect(0, 0, 400, 200), selectionGroup = true, stops = { "right" } }
			),
			button(2, 100, 100, { parent = 1 }),
			button(3, 600, 100),
		}
		expect(paths(grouped, "gamepad-unreachable")):toEqual { "Gui.Button3" }

		local focusEls = {
			button(1, 100, 100, { focus = { selectionImage = "hidden" }, path = "Gui.NoFocus" }),
			button(2, 300, 100, { focus = { selectionImage = "default", autoButtonColor = false }, path = "Gui.Flat" }),
		}
		local fRep = analyze(focusEls)
		expect(paths(fRep, "focus-hidden")):toEqual { "Gui.NoFocus" }
		expect(count(fRep, "press-feedback-missing")):toBe(0)
		expect(count(analyze(focusEls, nil, { gamepad = false }), "focus-hidden")):toBe(0)
		expect(paths(analyze(focusEls, nil, { pressFeedback = true }), "press-feedback-missing")):toEqual { "Gui.Flat" }
	end)

	it("bounds gap reads, counts scales, caps penalties and refuses malformed dumps", function()
		local gapEls: { Object }, n = { label(1, { rect = rect(0, 0, 500, 50) }) }, 64
		for i = 1, n do
			table.insert(gapEls, label(i + 1, { parent = 1, rect = rect(2 * i, 0, 1, 10) }))
		end
		local scene, reads = dump(gapEls), 0
		for _, element in scene.elements do
			local r = element.rect
			local x, y, width, height = r.x, r.y, r.width, r.height
			table.clear(r)
			r.y, r.width, r.height = y, width, height
			setmetatable(r, {
				__index = function(_: unknown, key: string): number
					assert(key == "x")
					reads += 1
					return x
				end,
			})
		end
		assert(Audit.analyze(scene).metrics.spacingValues == 1 and reads < 12 * n * n)

		local scaleEls: { Object } = {}
		for i = 1, 8 do
			table.insert(
				scaleEls,
				label(i, {
					rect = rect(10, 40 * i, 200, 30),
					text = textObj("Row", 10 + i, 30),
					padding = { left = i, top = 0, right = 0, bottom = 0 },
				})
			)
		end
		local sRep = analyze(scaleEls, nil, { maxTypeSizes = 6, maxSpacingValues = 4, maxInstances = 5 })
		assert(sRep.metrics.typeSizes == 8 and count(sRep, "type-scale") == 2 and sRep.metrics.spacingValues == 8)
		assert(count(sRep, "spacing-scale") == 4 and count(sRep, "instance-count") == 1 and sRep.score == 93)

		local capEls: { Object } = {}
		for i = 1, 12 do
			table.insert(capEls, button(i, 60 * i - 50, 100, { rect = rect(60 * i - 50, 100, 20, 20) }))
		end
		local cRep = analyze(capEls, nil, { gamepad = false, maxViolations = 5 })
		assert(
			count(cRep, "touch-target-small") == 12
				and cRep.rules["touch-target-small"].penalty == 20
				and cRep.score == 80
		)
		assert(#cRep.violations == 5 and cRep.omitted == 7)

		local function refuses(value: unknown, part: string)
			local ok, problem = pcall(Audit.decode, value)
			assert(not ok)
			expect(tostring(problem)):toContain(part)
		end
		refuses({ schemaVersion = 2 }, "schemaVersion")
		local base: Object =
			{ schemaVersion = 1, screen = { width = 10, height = 10 }, roots = {}, elements = { label(2) } }
		refuses(base, "must equal its position")
		base.elements = { label(1, { parent = 1 }) }
		refuses(base, "must name an earlier element")
		base.elements = { button(1, 0, 0, { next = { { direction = "sideways", path = "x" } } }) }
		refuses(base, "up, down, left or right")
	end)
end)

describe("ui audit collector", function()
	it("collects styled paint, typography and nested group transparency", function()
		local styled = instance(
			"TextLabel",
			"Styled",
			gui(30, 30, 100, 30, {
				Text = "Coins",
				TextSize = 8,
				TextColor3 = color(0, 0, 0),
				TextBounds = vector(40, 18),
				TextFits = true,
			})
		)
		styled.GetStyled = function(_self: unknown, key: string): unknown
			if key == "TextSize" then
				return 18
			elseif key == "TextColor3" then
				return color(1, 1, 1)
			end
			error "unstyled"
		end
		local game: Fake = {}
		local c1 = Collect.collect {
			roots = { instance("ScreenGui", "Gui", gui(0, 0, 800, 400), { styled }) },
			game = game,
		}
		assert(assert(c1.elements[1].text).size == 18 and assert(c1.elements[1].text).color.r == 1)

		local text = instance("TextLabel", "Text", gui(0, 0, 100, 30, { Text = "Text" }))
		local nested = instance("CanvasGroup", "Nested", gui(0, 0, 100, 30, { GroupTransparency = 0 }), { text })
		nested.GetStyled = function(_self: unknown, key: string): unknown
			assert(key == "GroupTransparency")
			return 0.5
		end
		local root = instance("CanvasGroup", "Root", gui(0, 0, 100, 30, { GroupTransparency = 0.5 }), { nested })
		local ancestor = instance("CanvasGroup", "Ancestor", gui(0, 0, 100, 30, { GroupTransparency = 0.5 }), { root })
		local c2 = Collect.collect { roots = { root }, game = game }
		assert(ancestor.Name == "Ancestor" and c2.roots[1].opacity == 0.25 and c2.elements[1].groupTransparency == 0.5)
		assert(c2.elements[2].opacity == 0.125 and Audit.decode(c2).elements[2].opacity == 0.125)
	end)

	it("dumps an injected instance tree with screen-space geometry", function()
		local other =
			instance("TextButton", "Other", gui(300, 60, 60, 48, { Selectable = true, AutoButtonColor = true }))
		local primary = instance(
			"TextButton",
			"Primary",
			gui(120, 60, 100, 48, {
				Selectable = true,
				Active = true,
				AutoButtonColor = false,
				Text = "Buy",
				ContentText = "Buy",
				TextSize = 18,
				TextBounds = vector(30, 18),
				TextFits = true,
				TextColor3 = color(1, 1, 1),
				TextTransparency = 0,
				FontFace = { Family = "rbxasset://fonts/families/Inter.json", Weight = { Value = 700 } },
				GuiState = { Name = "Idle" },
				NextSelectionRight = other,
				SelectionImageObject = instance(
					"Frame",
					"Invisible",
					gui(0, 0, 10, 10, { BackgroundTransparency = 1 })
				),
			})
		)
		local scroller = instance(
			"ScrollingFrame",
			"List",
			gui(100, 200, 200, 100, { AbsoluteWindowSize = vector(190, 100) }),
			{ instance("TextButton", "Inner", gui(110, 300, 60, 48, { Selectable = true })) }
		)
		local panel = instance("Frame", "Panel", gui(100, 50, 400, 300, { ClipsDescendants = true }), {
			instance("UIPadding", "Padding", {
				PaddingLeft = udim(0, 8),
				PaddingTop = udim(0.1, 0),
				PaddingRight = udim(0, 8),
				PaddingBottom = udim(0, 0),
			}),
			instance("UIListLayout", "Layout", { Padding = udim(0, 6), FillDirection = { Name = "Vertical" } }),
			primary,
			other,
			scroller,
		})
		local hidden = instance(
			"Frame",
			"Hidden",
			gui(0, 0, 50, 50, { Visible = false }),
			{ instance("TextLabel", "Ghost", gui(0, 0, 50, 20, { Text = "ghost" })) }
		)
		local folder = instance("Folder", "Group", {}, { instance("Frame", "Loose", gui(600, 10, 40, 40)) })
		local screen = instance(
			"ScreenGui",
			"Shop",
			gui(0, -36, 800, 436, { Enabled = true, DisplayOrder = 3, ScreenInsets = { Name = "CoreUISafeInsets" } }),
			{ panel, hidden, folder }
		)
		local playerGui = instance("PlayerGui", "PlayerGui", { SelectionImageObject = nil }, { screen })
		local player: Fake = {
			Name = "Player",
			FindFirstChildOfClass = function(_self: Fake, class: string): Fake?
				return if class == "PlayerGui" then playerGui else nil
			end,
		}
		local services: { [string]: Fake } = {
			GuiService = {
				SelectedObject = primary,
				GetGuiInset = function(_self: Fake): (Fake, Fake)
					return vector(0, 36), vector(0, 0)
				end,
			},
			Players = { LocalPlayer = player },
			Workspace = { CurrentCamera = { ViewportSize = vector(800, 436) } },
			StarterGui = instance("Folder", "StarterGui", {}),
		}
		local game: Fake = {
			GetService = function(_self: Fake, name: string): Fake
				return services[name]
			end,
		}
		local collected = Collect.collect {
			game = game,
			device = "tablet",
			input = { "touch", "gamepad" },
			safeAreaRoot = instance("ScreenGui", "Probe", gui(44, 0, 712, 400)),
			topbarSafeAreaRoot = instance("ScreenGui", "TopbarProbe", gui(164, -36, 636, 36)),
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
		assert(
			#collected.roots == 1
				and collected.roots[1].displayOrder == 3
				and collected.roots[1].screenInsets == "CoreUISafeInsets"
		)
		local byPath: { [string]: Audit.Element } = {}
		for _, element in collected.elements do
			byPath[element.path] = element
		end
		local panelEntry = byPath["PlayerGui.Shop.Panel"]
		expect(panelEntry.rect):toEqual { x = 100, y = 86, width = 400, height = 300 }
		expect(panelEntry.padding):toEqual { left = 8, top = 30, right = 8, bottom = 0 }
		expect(panelEntry.layout):toEqual { kind = "list", padding = 6, direction = "Vertical" }
		local primaryEntry = byPath["PlayerGui.Shop.Panel.Primary"]
		assert(
			primaryEntry.parent == panelEntry.index
				and primaryEntry.interactive
				and primaryEntry.selectable
				and primaryEntry.guiState == "Idle"
		)
		assert(
			assert(primaryEntry.text).bold
				and assert(primaryEntry.focus).selectionImage == "hidden"
				and not assert(primaryEntry.focus).autoButtonColor
		)
		expect(primaryEntry.clip):toEqual(panelEntry.rect)
		expect(primaryEntry.next):toEqual {
			{
				direction = "right",
				index = byPath["PlayerGui.Shop.Panel.Other"].index,
				path = "PlayerGui.Shop.Panel.Other",
			},
		}
		expect(byPath["PlayerGui.Shop.Panel.List.Inner"].scrollClip):toEqual {
			x = 100,
			y = 236,
			width = 190,
			height = 100,
		}
		assert(
			collected.selected == primaryEntry.index
				and not byPath["PlayerGui.Shop.Hidden.Ghost"].visible
				and byPath["PlayerGui.Shop.Group.Loose"].parent == nil
				and collected.instances == 12
		)
		local report = Audit.analyze(Audit.decode(collected))
		expect(paths(report, "focus-hidden")):toEqual { "PlayerGui.Shop.Panel.Primary" }
		expect(report.metrics.visible > 0):toBe(true)
	end)
end)

return nil
