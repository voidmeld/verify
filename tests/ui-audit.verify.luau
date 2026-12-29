--!strict

local Test = require "./harness"
local F = require "./lib/ui-fixture"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Audit = require "../src/roblox/ui-audit"
type Obj = F.Obj
local WHITE, BLACK, EMPTY = F.WHITE, F.BLACK, F.EMPTY_TEXT
local R, T, B, L, X, BG = F.aRect, F.auditText, F.auditBtn, F.auditLbl, F.auditBox, F.auditBackdrop
local dump, analyze, count, paths, links = F.auditDump, F.auditAnalyze, F.auditCount, F.auditPaths, F.auditDirLinks

local function bg(c: unknown, tr: number): Obj
	return { color = c, transparency = tr }
end

describe("ui audit analyzer", function()
	it("handles nested CanvasGroup opacity, flattening, full fade and invalid opacity evidence", function()
		local outer = X(1, "CanvasGroup", { groupTransparency = 0.5 })
		local inner = X(2, "CanvasGroup", { parent = 1, groupTransparency = 0.5 })
		local text = L(3, { parent = 2 })
		local value = dump { outer, inner, text }
		local rep = Audit.analyze(value)
		expect({
			value.elements[1].opacity,
			value.elements[3].opacity,
			count(rep, "contrast-low"),
			rep.metrics.contrastUnknown,
		}):toEqual { 0.5, 0.25, 1, 0 }
		inner.groupTransparency, outer.groupTransparency = 0, 0
		expect(count(analyze { outer, inner, text }, "contrast-low")):toBe(0)
		local flat = analyze {
			X(1, "CanvasGroup", { groupTransparency = 0.5, background = bg(WHITE, 0) }),
			L(2, { parent = 1 }),
		}
		expect({ count(flat, "contrast-low"), flat.metrics.contrastUnknown }):toEqual { 0, 1 }
		local faded = analyze {
			X(1, "CanvasGroup", { groupTransparency = 1 }),
			B(2, 100, 300, { parent = 1 }),
			L(3, { parent = 1, rect = R(100, 300, 1, 1) }),
		}
		expect({
			faded.metrics.texts,
			faded.metrics.interactive,
			count(faded, "text-truncated"),
			count(faded, "text-overlap"),
			count(faded, "contrast-low"),
		}):toEqual { 0, 1, 0, 0, 0 }
		for _, extra in
			{ { opacity = 0.5 }, { groupTransparency = 0.5 }, { class = "CanvasGroup", groupTransparency = 2 } }
		do
			expect((pcall(dump, { L(1, extra) }, nil))):toBe(false)
		end
		local sib = analyze {
			X(1, "Frame"),
			X(2, "CanvasGroup", { parent = 1, groupTransparency = 1 }),
			L(3, { parent = 1, background = bg(BLACK, 1) }),
		}
		expect({ count(sib, "contrast-low"), sib.metrics.contrastUnknown }):toEqual { 0, 0 }
	end)

	it("reports named failure attributes and compares paint order across ZIndexBehavior and roots", function()
		local value = dump {}
		value.failures = { { path = "Gui.Shop", attribute = "Failure", message = "the grid needs a horizontal list" } }
		local rep = Audit.analyze(value)
		expect({ paths(rep, "control-failed"), rep.violations[1].detail, count(analyze {}, "control-failed") }):toEqual {
			{ "Gui.Shop" },
			"Failure: the grid needs a horizontal list",
			0,
		}
		local scene = dump {
			L(1, { class = "Frame", zIndex = 1, order = 1 }),
			L(2, { parent = 1, zIndex = 50, order = 2 }),
			L(3, { class = "Frame", zIndex = 100, order = 3 }),
			L(4, { parent = 3, zIndex = 1, order = 4 }),
		}
		local left, right = scene.elements[4], scene.elements[2]
		scene.roots[1].zIndexBehavior = "Sibling"
		expect({
			Audit.isAbove(scene, left, right),
			Audit.isAbove(scene, right, left),
			Audit.isAbove(scene, left, scene.elements[3]),
			Audit.isAbove(scene, left, left),
		}):toEqual { true, false, false, false }
		local function above(): boolean
			return Audit.isAbove(scene, left, right)
		end
		scene.elements[3].zIndex = 1
		expect(above()):toBe(true)
		scene.elements[3].order = 0
		expect(above()):toBe(false)
		scene.roots[1].zIndexBehavior = "Global"
		expect(above()):toBe(false)
		left.zIndex = right.zIndex
		expect(above()):toBe(true)
		left.order = right.order
		expect(above()):toBe(false)
		left.root, scene.roots[2].displayOrder = 2, 2
		expect(above()):toBe(true)
		scene.roots[2].displayOrder = -1
		expect(above()):toBe(false)
		scene.roots[2].displayOrder = scene.roots[1].displayOrder
		expect(above()):toBe(false)
	end)

	it("skips invisible ink and world surfaces, and reports text intersections accurately", function()
		expect({
			count(analyze { L(1, { text = T("Reserve", 16, 50, BLACK, { transparency = 0 }) }) }, "contrast-low"),
			count(analyze { L(1, { text = T("Reserve", 16, 50, BLACK, { transparency = 1 }) }) }, "contrast-low"),
		}):toEqual { 1, 0 }
		local a, b = L(1, { rect = R(100, 100, 200, 30) }), L(2, { rect = R(120, 100, 200, 30), root = 2 })
		local scene = dump { a, b }
		expect(count(Audit.analyze(scene), "text-overlap")):toBe(1)
		scene.roots[2].world = true
		expect(count(Audit.analyze(scene), "text-overlap")):toBe(0)
		b.root = 1
		expect(count(analyze { a, b }, "text-overlap")):toBe(1)
		b.rect = R(180, 100, 200, 30)
		expect(count(analyze { a, b }, "text-overlap")):toBe(0)
		local target = B(2, 190, 100)
		expect(count(analyze { a, target }, "text-overlap")):toBe(1)
		target.parent = 1
		expect(count(analyze { a, target }, "text-overlap")):toBe(0)
		target.parent, target.background, target.text = nil, bg(BLACK, 1), EMPTY
		expect(count(analyze { a, target }, "text-overlap")):toBe(0)
	end)

	it("tracks backdrops, ancestor interactivity, inset viewports, nested groups and modal dismiss targets", function()
		local target, scrim = B(1, 100, 100), BG(2)
		expect(count(analyze { target, scrim }, "action-covered")):toBe(1)
		target.interactable, target.selectable = false, false
		expect(count(analyze { target, scrim }, "action-covered")):toBe(0)
		local evidence = dump {
			B(1, 100, 100),
			X(2, "Frame", {
				path = "Gui.Modal",
				rect = R(0, 0, 800, 400),
				background = bg(BLACK, 1),
				interactable = false,
				zIndex = 10,
			}),
			X(3, "Frame", {
				path = "Gui.Modal.Group",
				parent = 2,
				rect = R(0, 0, 800, 400),
				background = bg(BLACK, 1),
				interactable = true,
			}),
			BG(4, { parent = 3, interactable = true, zIndex = nil }),
		}
		expect({
			count(Audit.analyze(evidence), "action-covered"),
			evidence.elements[2].interactable,
			evidence.elements[4].interactable,
		}):toEqual { 0, false, true }
		evidence.elements[2].interactable = true
		expect(count(Audit.analyze(evidence), "action-covered")):toBe(1)
		evidence.elements[2].interactable = false
		local sibling = dump { B(1, 100, 100), BG(2, { zIndex = 20 }) }
		table.insert(evidence.elements, sibling.elements[2])
		evidence.elements[5].index = 5
		expect(count(Audit.analyze(evidence), "action-covered")):toBe(1)
		local anc = dump {
			X(1, "Frame", { interactable = false }),
			B(2, 100, 100, { parent = 1, text = T("Go", 18, 20, BLACK) }),
		}
		local inactive = Audit.analyze(anc)
		anc.elements[1].interactable = true
		local active = Audit.analyze(anc)
		expect({
			inactive.metrics.selectable,
			count(inactive, "contrast-low"),
			active.metrics.selectable,
			count(active, "contrast-low"),
		}):toEqual { 0, 0, 1, 1 }
		local inset = R(0, 58, 800, 342)
		local clipped = dump { B(1, 100, 100), BG(2, { clip = inset }), B(3, 100, 200, { zIndex = 11 }) }
		clipped.roots[1].rect = { x = 0, y = 58, width = 800, height = 342 }
		local cRep = Audit.analyze(clipped)
		expect({ count(cRep, "action-covered"), count(cRep, "gamepad-unreachable"), count(cRep, "text-overlap") }):toEqual {
			1,
			0,
			0,
		}
		local nested = analyze {
			X(1, "TextLabel", { selectionGroup = true, stops = { "up", "down", "left", "right" } }),
			B(2, 100, 100, { parent = 1 }),
			L(3, { parent = 1, selectionGroup = true }),
			B(4, 100, 200, { parent = 3 }),
		}
		expect(count(nested, "gamepad-unreachable")):toBe(0)
		local modalScrim = BG(3)
		local safe = { safeArea = R(20, 20, 760, 360) }
		local modal = analyze(
			{ B(1, 100, 100), B(2, 130, 100), modalScrim, B(4, 10, 30, { zIndex = 11 }), B(5, 40, 30, { zIndex = 11 }) },
			safe
		)
		expect({
			count(modal, "interactive-overlap"),
			modal.metrics.interactive,
			count(modal, "gamepad-unreachable"),
			paths(modal, "outside-safe-area"),
		}):toEqual { 1, 3, 0, { "Gui.Button4" } }
		local blocked =
			analyze { B(1, 100, 100), B(2, 130, 100), modalScrim, B(4, 100, 100, { selectable = false, zIndex = 11 }) }
		expect({ paths(blocked, "gamepad-unreachable"), blocked.metrics.selectable }):toEqual { { "Gui.Button4" }, 0 }
		modalScrim.selectable, modalScrim.index = true, 1
		expect(count(analyze({ modalScrim }, safe), "outside-safe-area")):toBe(1)
	end)

	it("scores clean UI at 100 and detects truncation, clipping and scroll clips", function()
		local clean = analyze { B(1, 100, 100), B(2, 200, 100), L(3) }
		expect({
			clean.score,
			#clean.violations,
			clean.metrics.visible,
			clean.metrics.interactive,
			clean.metrics.texts,
			clean.metrics.selectable,
			clean.metrics.reachable,
		}):toEqual { 100, 0, 3, 2, 3, 2, 2 }
		local fits = analyze {
			L(1, {
				path = "Gui.Rounded",
				rect = R(100, 300, 28, 16),
				text = T("NEW", 16, 28, WHITE, { fits = false, truncate = "None" }),
			}),
			L(2, {
				path = "Gui.Ellipsis",
				rect = R(100, 340, 60, 16),
				text = T("A long name", 16, 60, WHITE, { fits = false, truncate = "AtEnd" }),
			}),
		}
		expect(paths(fits, "text-truncated")):toEqual { "Gui.Ellipsis" }
		local clipped = analyze {
			L(1, { text = T("A long label", 16, 300, WHITE, { fits = false }) }),
			L(2, { clip = R(100, 300, 100, 30), path = "Gui.Clipped" }),
			L(3, { scrollClip = R(100, 300, 100, 30), path = "Gui.Scrolled" }),
			L(4, { path = "Gui.Scaled", text = T("Scaled", 40, 400, WHITE, { scaled = true }) }),
		}
		expect({
			paths(clipped, "text-truncated"),
			paths(clipped, "text-clipped"),
			count(clipped, "text-overlap"),
			clipped.score,
		}):toEqual {
			{ "Gui.Label1" },
			{ "Gui.Clipped" },
			6,
			68,
		}
		local scroll = L(1, { clip = R(100, 300, 100, 30), scrollClip = R(100, 300, 90, 30) })
		expect(count(analyze { scroll }, "text-clipped")):toBe(0)
		scroll.clip = R(100, 300, 80, 30)
		expect(count(analyze { scroll }, "text-clipped")):toBe(1)
	end)

	it("measures contrast against composited backgrounds and enforces safe area, size and overlap rules", function()
		local gray: Obj, mid: Obj = { r = 0.5, g = 0.5, b = 0.5 }, { r = 0.35, g = 0.35, b = 0.35 }
		local rep = analyze {
			L(
				1,
				{ path = "Gui.Low", background = bg(gray, 0), text = T("Low", 16, 30, { r = 0.6, g = 0.6, b = 0.6 }) }
			),
			L(2, { path = "Gui.Large", text = T("Large", 30, 60, mid) }),
			L(3, { path = "Gui.Small", text = T("Small", 14, 40, mid) }),
			L(4, { path = "Gui.OverImage", background = bg(BLACK, 1), image = { transparency = 0 } }),
			L(5, { path = "Gui.OverWorld", background = bg(BLACK, 0.5) }),
			L(6, {
				path = "Gui.Disabled",
				interactive = true,
				interactable = false,
				text = T("Buy", 14, 30, { r = 0.2, g = 0.2, b = 0.2 }),
			}),
		}
		expect({ paths(rep, "contrast-low"), rep.metrics.contrastUnknown }):toEqual { { "Gui.Low", "Gui.Small" }, 2 }
		expect(Audit.contrastRatio(WHITE, BLACK)):toBeCloseTo(21)
		local host = X(1, "Frame", { path = "Gui.Host", order = 1 })
		local fill = X(2, "Frame", { path = "Gui.Host.Fill", parent = 1, order = 2, background = bg(WHITE, 0) })
		local over = L(3, {
			path = "Gui.Host.OverFill",
			parent = 1,
			order = 3,
			background = bg(BLACK, 1),
			text = T("All", 14, 20, BLACK),
		})
		expect(count(analyze { host, fill, over }, "contrast-low")):toBe(0)
		over.index, over.order, over.path = 2, 2, "Gui.Host.Alone"
		expect(count(analyze { host, over }, "contrast-low")):toBe(1)
		local topbar = analyze({
			B(1, 700, 4, { path = "Gui.TopbarAction" }),
			B(2, 20, 4, { path = "Gui.OverCoreButtons" }),
			B(3, 300, 100, { path = "Gui.Content" }),
		}, { safeArea = R(0, 58, 800, 342), topbarSafeArea = R(164, 0, 636, 58) })
		expect({
			paths(topbar, "outside-safe-area"),
			paths(
				analyze({ B(1, 700, 4, { path = "Gui.TopbarAction" }) }, { safeArea = R(0, 58, 800, 342) }),
				"outside-safe-area"
			),
		}):toEqual { { "Gui.OverCoreButtons" }, { "Gui.TopbarAction" } }
		local geom = analyze({
			B(1, 780, 100, { path = "Gui.Edge" }),
			B(2, 100, 2, { path = "Gui.Notch" }),
			B(3, 300, 100, { path = "Gui.Tiny", rect = R(300, 100, 30, 30) }),
			B(4, 500, 100, { path = "Gui.Under" }),
			B(5, 520, 110, { path = "Gui.Over" }),
			B(6, 520, 110, { path = "Overlay.Other", root = 2 }),
		}, { safeArea = R(0, 30, 800, 370) })
		expect({
			paths(geom, "offscreen"),
			paths(geom, "outside-safe-area"),
			paths(geom, "touch-target-small"),
			paths(geom, "interactive-overlap"),
		}):toEqual {
			{ "Gui.Edge" },
			{ "Gui.Notch" },
			{ "Gui.Tiny" },
			{ "Gui.Over" },
		}
		local layered = analyze {
			B(1, 0, 0, { path = "Gui.Scrim", rect = R(0, 0, 800, 400) }),
			B(2, 300, 150, { path = "Gui.Close" }),
			B(3, 320, 160, { path = "Gui.Partial" }),
		}
		local mouse = analyze({ B(1, 100, 100, { rect = R(100, 100, 20, 20) }) }, { input = { "mouse" } })
		expect({
			paths(layered, "interactive-overlap"),
			count(analyze({ B(1, 100, 100) }, { scale = 2 }), "touch-target-small"),
			count(mouse, "touch-target-small"),
			count(mouse, "gamepad-unreachable"),
		}):toEqual { { "Gui.Partial" }, 1, 0, 0 }
	end)

	it("follows gamepad transit containers, selection links, stops, focus and press feedback", function()
		for _, class in { "Frame", "ScrollingFrame" } do
			local function check(extra: Obj?): Audit.Report
				local c = F.merge({
					index = 2,
					root = 1,
					class = class,
					path = "Gui.Node2",
					rect = R(200, 100, 60, 48),
					visible = true,
					interactive = false,
					selectable = true,
					interactable = true,
					next = links(3),
					background = bg(BLACK, 1),
				}, extra)
				return analyze { B(1, 100, 100, { next = links(2) }), c, B(3, 300, 100, { next = links(1) }) }
			end
			local valid = check()
			expect({
				count(valid, "selection-link-broken"),
				count(valid, "gamepad-unreachable"),
				valid.metrics.selectable,
				valid.metrics.reachable,
			}):toEqual { 0, 0, 2, 2 }
			for _, invalid in { { selectable = false }, { visible = false }, { interactable = false } } do
				local blocked = check(invalid)
				expect({ paths(blocked, "gamepad-unreachable"), count(blocked, "selection-link-broken") }):toEqual {
					{ "Gui.Button3" },
					4,
				}
			end
		end
		local nav = analyze {
			B(1, 100, 100, { next = links(3, "Gui.Button3") }),
			B(2, 200, 100),
			B(3, 300, 100, { next = links(1, "Gui.Button1") }),
			B(4, 100, 250, { selectable = false, path = "Gui.Mouse" }),
			B(5, 400, 250, { next = { { direction = "left", path = "Hidden.Thing" } }, path = "Gui.Broken" }),
		}
		expect({ paths(nav, "gamepad-unreachable"), paths(nav, "selection-link-broken"), nav.metrics.reachable }):toEqual {
			{ "Gui.Broken", "Gui.Button2", "Gui.Mouse" },
			{ "Gui.Broken" },
			2,
		}
		local grouped = analyze {
			X(1, "Frame", { path = "Gui.Group", rect = R(0, 0, 400, 200), selectionGroup = true, stops = { "right" } }),
			B(2, 100, 100, { parent = 1 }),
			B(3, 600, 100),
		}
		expect(paths(grouped, "gamepad-unreachable")):toEqual { "Gui.Button3" }
		local focusEls = {
			B(1, 100, 100, { focus = { selectionImage = "hidden" }, path = "Gui.NoFocus" }),
			B(2, 300, 100, { focus = { selectionImage = "default", autoButtonColor = false }, path = "Gui.Flat" }),
		}
		local fRep = analyze(focusEls)
		expect({
			paths(fRep, "focus-hidden"),
			count(fRep, "press-feedback-missing"),
			count(analyze(focusEls, nil, { gamepad = false }), "focus-hidden"),
			paths(analyze(focusEls, nil, { pressFeedback = true }), "press-feedback-missing"),
		}):toEqual { { "Gui.NoFocus" }, 0, 0, { "Gui.Flat" } }
	end)

	it("bounds gap reads, counts scales, caps penalties and refuses malformed dumps", function()
		local gapEls: { Obj }, n = { L(1, { rect = R(0, 0, 500, 50) }) }, 64
		for i = 1, n do
			table.insert(gapEls, L(i + 1, { parent = 1, rect = R(2 * i, 0, 1, 10) }))
		end
		local scene, reads = dump(gapEls), 0
		for _, el in scene.elements do
			local r = el.rect
			local x, y, w, h = r.x, r.y, r.width, r.height
			table.clear(r)
			r.y, r.width, r.height = y, w, h
			setmetatable(r, {
				__index = function(_: unknown, key: string): number
					assert(key == "x")
					reads += 1
					return x
				end,
			})
		end
		assert(Audit.analyze(scene).metrics.spacingValues == 1 and reads < 12 * n * n)
		local scaleEls: { Obj }, capEls: { Obj } = {}, {}
		for i = 1, 8 do
			table.insert(
				scaleEls,
				L(i, {
					rect = R(10, 40 * i, 200, 30),
					text = T("Row", 10 + i, 30),
					padding = { left = i, top = 0, right = 0, bottom = 0 },
				})
			)
		end
		for i = 1, 12 do
			table.insert(capEls, B(i, 60 * i - 50, 100, { rect = R(60 * i - 50, 100, 20, 20) }))
		end
		local sRep = analyze(scaleEls, nil, { maxTypeSizes = 6, maxSpacingValues = 4, maxInstances = 5 })
		local cRep = analyze(capEls, nil, { gamepad = false, maxViolations = 5 })
		expect({
			sRep.metrics.typeSizes,
			count(sRep, "type-scale"),
			sRep.metrics.spacingValues,
			count(sRep, "spacing-scale"),
			count(sRep, "instance-count"),
			sRep.score,
		}):toEqual { 8, 2, 8, 4, 1, 93 }
		expect({
			count(cRep, "touch-target-small"),
			cRep.rules["touch-target-small"].penalty,
			cRep.score,
			#cRep.violations,
			cRep.omitted,
		}):toEqual { 12, 20, 80, 5, 7 }
		local function refuses(value: unknown, part: string)
			local ok, problem = pcall(Audit.decode, value)
			assert(not ok)
			expect(tostring(problem)):toContain(part)
		end
		refuses({ schemaVersion = 2 }, "schemaVersion")
		local base: Obj = { schemaVersion = 1, screen = { width = 10, height = 10 }, roots = {}, elements = { L(2) } }
		refuses(base, "must equal its position")
		base.elements = { L(1, { parent = 1 }) }
		refuses(base, "must name an earlier element")
		base.elements = { B(1, 0, 0, { next = { { direction = "sideways", path = "x" } } }) }
		refuses(base, "up, down, left or right")
	end)
end)

return nil
