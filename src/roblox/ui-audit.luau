--!strict

local Dump = require "./ui-audit-dump"
local Navigation = require "./ui-audit-navigation"
local Scene = require "./ui-audit-scene"

export type Rect = Dump.Rect
export type Color = Dump.Color
export type Insets = Dump.Insets
export type Screen = Dump.Screen
export type Root = Dump.Root
export type Text = Dump.Text
export type Focus = Dump.Focus
export type Link = Dump.Link
export type Layout = Dump.Layout
export type Element = Dump.Element
export type Dump = Dump.Dump
export type Severity = "high" | "medium" | "low"
export type Violation = { rule: string, severity: Severity, path: string, detail: string, value: number? }
export type RuleSummary = { count: number, severity: Severity, penalty: number }
export type Metrics = {
	elements: number,
	visible: number,
	interactive: number,
	texts: number,
	instances: number,
	typeSizes: number,
	spacingValues: number,
	contrastUnknown: number,
	selectable: number,
	reachable: number,
}
export type Report = {
	schemaVersion: number,
	score: number,
	device: string?,
	rules: { [string]: RuleSummary },
	violations: { Violation },
	omitted: number,
	metrics: Metrics,
	options: ResolvedOptions,
}
export type Options = {
	minTouchTarget: number?,
	touch: boolean?,
	gamepad: boolean?,
	contrast: number?,
	largeContrast: number?,
	largeTextSize: number?,
	largeBoldTextSize: number?,
	maxTypeSizes: number?,
	maxSpacingValues: number?,
	maxInstances: number?,
	pressFeedback: boolean?,
	weights: { high: number?, medium: number?, low: number? }?,
	ruleCap: number?,
	maxViolations: number?,
}
export type ResolvedOptions = {
	minTouchTarget: number,
	touch: boolean,
	gamepad: boolean,
	contrast: number,
	largeContrast: number,
	largeTextSize: number,
	largeBoldTextSize: number,
	maxTypeSizes: number,
	maxSpacingValues: number,
	maxInstances: number,
	pressFeedback: boolean,
	weights: { high: number, medium: number, low: number },
	ruleCap: number,
	maxViolations: number,
}

local EDGE, inside = Scene.EDGE, Scene.inside
local RANK: { [Severity]: number } = { high = 1, medium = 2, low = 3 }
local RULES: { [string]: Severity } = {
	["control-failed"] = "high",
	["text-truncated"] = "high",
	["text-clipped"] = "high",
	["contrast-low"] = "high",
	["offscreen"] = "high",
	["outside-safe-area"] = "medium",
	["touch-target-small"] = "medium",
	["interactive-overlap"] = "medium",
	["text-overlap"] = "high",
	["action-covered"] = "high",
	["gamepad-unreachable"] = "medium",
	["focus-hidden"] = "medium",
	["selection-link-broken"] = "low",
	["press-feedback-missing"] = "low",
	["type-scale"] = "low",
	["spacing-scale"] = "low",
	["instance-count"] = "low",
}

local function resolve(options: Options?, screen: Screen): ResolvedOptions
	local g: Options = options or {}
	local w: { high: number?, medium: number?, low: number? } = g.weights or {}
	local input = screen.input
	return {
		minTouchTarget = g.minTouchTarget or 44,
		touch = if g.touch ~= nil then g.touch else (#input == 0 or table.find(input, "touch") ~= nil),
		gamepad = if g.gamepad ~= nil then g.gamepad else (#input == 0 or table.find(input, "gamepad") ~= nil),
		contrast = g.contrast or 4.5,
		largeContrast = g.largeContrast or 3,
		largeTextSize = g.largeTextSize or 24,
		largeBoldTextSize = g.largeBoldTextSize or 18.66,
		maxTypeSizes = g.maxTypeSizes or 6,
		maxSpacingValues = g.maxSpacingValues or 8,
		maxInstances = g.maxInstances or 3000,
		pressFeedback = g.pressFeedback == true,
		weights = { high = w.high or 6, medium = w.medium or 3, low = w.low or 1 },
		ruleCap = g.ruleCap or 20,
		maxViolations = g.maxViolations or 200,
	}
end

local function channel(c: number): number
	return if c <= 0.03928 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
end

local function ratio(left: Color, right: Color): number
	local a = 0.2126 * channel(left.r) + 0.7152 * channel(left.g) + 0.0722 * channel(left.b)
	local b = 0.2126 * channel(right.r) + 0.7152 * channel(right.g) + 0.0722 * channel(right.b)
	return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05)
end

local function round(v: number): number
	return math.floor(v + 0.5)
end

local function sized(width: number, height: number): string
	return `{round(width)}x{round(height)}`
end

local function aligned(alignment: string?, start: number, room: number, extent: number): number
	return if alignment == "Left" or alignment == "Top"
		then start
		elseif alignment == "Right" or alignment == "Bottom" then start + room - extent
		else start + (room - extent) / 2
end

local function overlap(left: Rect, right: Rect): Rect?
	local shared = Dump.intersect(left, right)
	return if shared and shared.width > EDGE and shared.height > EDGE then shared else nil
end

type Span = { start: number, extent: number, from: number, breadth: number }
local function gapsBetween(spans: { Span }): { number }
	local gaps: { number } = {}
	for i, left in spans do
		local stop, nearest = left.start + left.extent, math.huge
		for j, other in spans do
			if j ~= i and other.start >= stop then
				nearest = math.min(nearest, other.start)
			end
		end
		for j, right in spans do
			local shared = math.min(left.from + left.breadth, right.from + right.breadth)
				- math.max(left.from, right.from)
			local gap = right.start - stop
			if
				j ~= i
				and right.start == nearest
				and gap >= 1
				and gap <= 128
				and shared > 0.5 * math.min(left.breadth, right.breadth)
			then
				table.insert(gaps, gap)
			end
		end
	end
	return gaps
end

local function analyze(dump: Dump, options: Options?): Report
	local resolved = resolve(options, dump.screen)
	local violations: { Violation }, rules: { [string]: RuleSummary } = {}, {}
	local function add(rule: string, path: string, detail: string, value: number?)
		local severity: Severity = RULES[rule]
		local weight = if severity == "high"
			then resolved.weights.high
			elseif severity == "medium" then resolved.weights.medium
			else resolved.weights.low
		local summary = rules[rule] or { count = 0, severity = severity, penalty = 0 }
		rules[rule] = summary
		summary.count += 1
		summary.penalty += weight
		table.insert(violations, { rule = rule, severity = severity, path = path, detail = detail, value = value })
	end
	for _, failure in dump.failures or {} do
		add("control-failed", failure.path, `{failure.attribute}: {failure.message}`)
	end
	local scene = Scene.create(dump)
	local elements, shownRects, backdrops = scene.elements, scene.shown, scene.backdrops
	local onScreen, canInteract = scene.onScreen, scene.interactable
	for _, entry in scene.covered do
		add("action-covered", entry.element.path, "an active backdrop covers the control: " .. entry.by.path)
	end
	local screen = dump.screen
	local screenRect: Rect = { x = 0, y = 0, width = screen.width, height = screen.height }
	local visible, interactiveCount, texts, contrastUnknown = 0, 0, 0, 0

	local typeSizes: { [number]: boolean }, spacing: { [number]: boolean } = {}, {}
	local function addSpacing(v: number?)
		if v ~= nil and v >= 1 then
			spacing[round(v)] = true
		end
	end

	local function auditContrast(el: Element, text: Text)
		local onBlack, onWhite = scene.project(el, nil, 0)
		local inkBlack, inkWhite = scene.project(el, text.color, 1 - text.transparency)
		if onBlack == nil or onWhite == nil or inkBlack == nil or inkWhite == nil then
			contrastUnknown += 1
		elseif not el.interactive or canInteract[el.index] then
			local first, second = ratio(inkBlack, onBlack), ratio(inkWhite, onWhite)
			local large = text.size >= resolved.largeTextSize * screen.scale
				or (text.bold and text.size >= resolved.largeBoldTextSize * screen.scale)
			local required = if large then resolved.largeContrast else resolved.contrast
			local worst = math.min(first, second)
			if math.max(first, second) < required then
				local detail = ("contrast %.2f:1 is below %.1f:1"):format(worst, required)
				add("contrast-low", el.path, detail, math.floor(worst * 100) / 100)
			elseif worst < required then
				contrastUnknown += 1
			end
		end
	end

	local children: { [number]: { Element } }, interactive: { Element }, inks: { [number]: Rect } = {}, {}, {}
	for _, el in elements do
		local shown = shownRects[el.index]
		if shown == nil then
			continue
		end
		visible += 1
		interactiveCount += if el.interactive then 1 else 0
		if el.parent ~= nil then
			local list = children[el.parent] or {}
			children[el.parent] = list
			table.insert(list, el)
		end
		local screenSpace = onScreen(el)
		if el.interactive and screenSpace then
			table.insert(interactive, el)
		end
		local tv = el.text
		local texted = tv ~= nil and tv.content ~= "" and (el.opacity or 1) > 0
		texts += if texted then 1 else 0
		if tv ~= nil and texted and tv.transparency < 1 then
			local box, bw, bh = el.rect, tv.bounds.width, tv.bounds.height
			inks[el.index] = Dump.intersect({
				x = aligned(tv.xAlignment, box.x, box.width, bw),
				y = aligned(tv.yAlignment, box.y, box.height, bh),
				width = bw,
				height = bh,
			}, shown)
			local overflows = not tv.scaled and (bw > box.width + EDGE or bh > box.height + EDGE)
			if (tv.fits == false and tv.truncate ~= nil and tv.truncate ~= "None") or overflows then
				local detail = `text needs {sized(bw, bh)} but has {sized(box.width, box.height)}`
				add("text-truncated", el.path, detail, bw - box.width)
			end
			local expected = Dump.intersect(box, el.scrollClip) or box
			if el.clip ~= nil and expected.width * expected.height > 0 and not inside(expected, el.clip) then
				add("text-clipped", el.path, "an ancestor that clips its descendants cuts the text")
			end
			if not tv.scaled then
				typeSizes[round(tv.size)] = true
			end
			auditContrast(el, tv)
		end
		if screenSpace and (el.interactive or (tv ~= nil and tv.content ~= "")) then
			if not inside(shown, screenRect) then
				add("offscreen", el.path, "the element extends past the screen edge")
			elseif
				not backdrops[el.index]
				and screen.safeArea ~= nil
				and not inside(shown, screen.safeArea)
				and not (screen.topbarSafeArea ~= nil and inside(shown, screen.topbarSafeArea))
			then
				add("outside-safe-area", el.path, "the element extends past the safe area")
			end
		end
		if el.interactive and screenSpace and resolved.touch then
			local minT, smaller = resolved.minTouchTarget * screen.scale, math.min(el.rect.width, el.rect.height)
			if smaller < minT then
				local detail = `touch target {sized(el.rect.width, el.rect.height)} is below {round(minT)}`
				add("touch-target-small", el.path, detail, smaller)
			end
		end
		if el.interactive and el.focus ~= nil then
			local f = el.focus
			if resolved.gamepad and el.selectable and f.selectionImage == "hidden" then
				add("focus-hidden", el.path, "the selection image is invisible")
			end
			if
				resolved.pressFeedback
				and f.autoButtonColor == false
				and not f.hoverImage
				and not f.pressedImage
				and not f.stateStyled
			then
				add("press-feedback-missing", el.path, "the button shows no hover or press state")
			end
		end
		if el.padding ~= nil then
			for _, side in { el.padding.left, el.padding.top, el.padding.right, el.padding.bottom } do
				addSpacing(side)
			end
		end
		if el.layout ~= nil then
			addSpacing(el.layout.padding)
		end
	end

	for _, list in children do
		local across: { Span }, down: { Span } = {}, {}
		for i, el in list do
			local r = el.rect
			across[i] = { start = r.x, extent = r.width, from = r.y, breadth = r.height }
			down[i] = { start = r.y, extent = r.height, from = r.x, breadth = r.width }
		end
		for _, spans in { across, down } do
			for _, gap in gapsBetween(spans) do
				addSpacing(gap)
			end
		end
	end

	for li, left in elements do
		local textRect = inks[left.index]
		if textRect == nil then
			continue
		end
		for _, right in elements do
			if
				left == right
				or shownRects[right.index] == nil
				or scene.related(left, right)
				or (left.root ~= right.root and not (onScreen(left) and onScreen(right)))
			then
				continue
			end
			local other: Rect? = inks[right.index]
			if other ~= nil and right.index < li then
				continue
			end
			if
				other == nil
				and right.interactive
				and canInteract[right.index]
				and not backdrops[right.index]
				and (right.background.transparency < 1 or (right.image ~= nil and right.image.transparency < 1))
			then
				other = shownRects[right.index]
			end
			if other then
				local shared = overlap(textRect, other)
				if shared then
					add("text-overlap", left.path, "text overlaps " .. right.path, shared.width * shared.height)
				end
			end
		end
	end
	for i, left in interactive do
		for j = i + 1, #interactive do
			local right = interactive[j]
			local first, second = shownRects[left.index], shownRects[right.index]
			if first == nil or second == nil or left.root ~= right.root or scene.related(left, right) then
				continue
			end
			local shared = overlap(first, second)
			if shared and not inside(first, second) and not inside(second, first) then
				local detail = `overlaps {left.path} by {sized(shared.width, shared.height)}`
				add("interactive-overlap", right.path, detail, shared.width * shared.height)
			end
		end
	end

	local selectable, reachable = 0, 0
	if resolved.gamepad then
		selectable, reachable = Navigation.audit(scene, dump.selected, add)
	end

	local function checkScale(set: { [number]: boolean }, limit: number, rule: string, label: string): number
		local values: { number } = {}
		for v in set do
			table.insert(values, v)
		end
		table.sort(values)
		for i = limit + 1, #values do
			add(rule, "", ("%d distinct %s exceed %d"):format(#values, label, limit), values[i])
		end
		return #values
	end
	local typeSizeCount = checkScale(typeSizes, resolved.maxTypeSizes, "type-scale", "text sizes")
	local spacingCount = checkScale(spacing, resolved.maxSpacingValues, "spacing-scale", "spacing values")
	if dump.instances > resolved.maxInstances then
		local detail = `{dump.instances} interface instances exceed {resolved.maxInstances}`
		add("instance-count", "", detail, dump.instances)
	end

	local totalPenalty = 0
	for _, summary in rules do
		summary.penalty = math.min(resolved.ruleCap, summary.penalty)
		totalPenalty += summary.penalty
	end
	table.sort(violations, function(a: Violation, b: Violation)
		if RANK[a.severity] ~= RANK[b.severity] then
			return RANK[a.severity] < RANK[b.severity]
		end
		return if a.rule ~= b.rule then a.rule < b.rule else a.path < b.path
	end)
	local kept = table.move(violations, 1, math.min(#violations, resolved.maxViolations), 1, {})
	return {
		schemaVersion = Dump.SCHEMA_VERSION,
		score = math.max(0, math.floor((100 - totalPenalty) * 10 + 0.5) / 10),
		device = screen.device,
		rules = rules,
		violations = kept,
		omitted = #violations - #kept,
		metrics = {
			elements = #elements,
			visible = visible,
			interactive = interactiveCount,
			texts = texts,
			instances = dump.instances,
			typeSizes = typeSizeCount,
			spacingValues = spacingCount,
			contrastUnknown = contrastUnknown,
			selectable = selectable,
			reachable = reachable,
		},
		options = resolved,
	}
end

return {
	SCHEMA_VERSION = Dump.SCHEMA_VERSION,
	RULES = RULES,
	decode = Dump.decode,
	analyze = analyze,
	contrastRatio = ratio,
	intersect = Dump.intersect,
	isAbove = Scene.isAbove,
}
