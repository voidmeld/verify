--!strict

local Dump = require "./ui-audit-dump"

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

local EDGE = 1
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

local function inside(v: Rect, b: Rect, tol: number): boolean
	return v.x >= b.x - tol
		and v.y >= b.y - tol
		and v.x + v.width <= b.x + b.width + tol
		and v.y + v.height <= b.y + b.height + tol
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

local function orderedAbove(roots: { [number]: Root }, elements: { Element }, left: Element, right: Element): boolean
	if left.root ~= right.root then
		return (roots[left.root].displayOrder or 0) > (roots[right.root].displayOrder or 0)
	end
	if roots[left.root].zIndexBehavior == "Global" then
		return if left.zIndex ~= right.zIndex then left.zIndex > right.zIndex else left.order > right.order
	end
	local lb, rb: { Element } = { left }, { right }
	local p = left.parent
	while p do
		table.insert(lb, elements[p])
		p = elements[p].parent
	end
	p = right.parent
	while p do
		table.insert(rb, elements[p])
		p = elements[p].parent
	end
	local li, ri = #lb, #rb
	while li >= 1 and ri >= 1 do
		local a, b = lb[li], rb[ri]
		if a.index ~= b.index then
			return if a.zIndex ~= b.zIndex then a.zIndex > b.zIndex else a.order > b.order
		end
		li -= 1
		ri -= 1
	end
	return false
end

local function isAbove(dump: Dump, left: Element, right: Element): boolean
	local roots: { [number]: Root } = {}
	for _, root in dump.roots do
		roots[root.index] = root
	end
	return orderedAbove(roots, dump.elements, left, right)
end

local function hasMedia(el: Element): boolean
	return (el.text ~= nil and el.text.content ~= "") or (el.image ~= nil and el.image.transparency < 1)
end

local function analyze(dump: Dump, options: Options?): Report
	local resolved = resolve(options, dump.screen)
	local violations: { Violation }, counts: { [string]: number }, penalties: { [string]: number } = {}, {}, {}
	local function addPath(rule: string, path: string, detail: string, value: number?)
		local sev: Severity = RULES[rule]
		counts[rule] = (counts[rule] or 0) + 1
		local w = if sev == "high"
			then resolved.weights.high
			elseif sev == "medium" then resolved.weights.medium
			else resolved.weights.low
		penalties[rule] = (penalties[rule] or 0) + w
		table.insert(violations, { rule = rule, severity = sev, path = path, detail = detail, value = value })
	end
	local function add(rule: string, element: Element?, detail: string, value: number?)
		addPath(rule, if element ~= nil then element.path else "", detail, value)
	end
	for _, failure in dump.failures or {} do
		addPath("control-failed", failure.path, `{failure.attribute}: {failure.message}`)
	end

	local roots: { [number]: Root } = {}
	for _, root in dump.roots do
		roots[root.index] = root
	end
	local screenRect: Rect = { x = 0, y = 0, width = dump.screen.width, height = dump.screen.height }
	local elements = dump.elements
	local visibleRects: { [number]: Rect? } = {}
	local canInteractMap: { [number]: boolean } = {}
	local hasChildMedia: { [number]: boolean } = {}
	local metrics: Metrics = {
		elements = #elements,
		visible = 0,
		interactive = 0,
		texts = 0,
		instances = dump.instances,
		typeSizes = 0,
		spacingValues = 0,
		contrastUnknown = 0,
		selectable = 0,
		reachable = 0,
	}
	local function onScreen(el: Element): boolean
		local root = roots[el.root]
		return root == nil or not root.world
	end
	local function ancestorOf(candidate: number, el: Element): boolean
		local cursor = el.parent
		while cursor ~= nil do
			if cursor == candidate then
				return true
			end
			cursor = elements[cursor].parent
		end
		return false
	end

	for _, el in elements do
		canInteractMap[el.index] = el.interactable and (el.parent == nil or canInteractMap[el.parent] == true)
		if el.visible and hasMedia(el) then
			local p = el.parent
			while p ~= nil and not hasChildMedia[p] do
				hasChildMedia[p] = true
				p = elements[p].parent
			end
		end
		local root = roots[el.root]
		if not el.visible or (root ~= nil and not root.enabled) then
			continue
		end
		local shown = Dump.intersect(Dump.intersect(el.rect, el.clip), el.scrollClip) or el.rect
		if shown.width * shown.height <= 0 then
			continue
		end
		visibleRects[el.index] = shown
		metrics.visible += 1
		if el.interactive then
			metrics.interactive += 1
		end
		if el.text ~= nil and el.text.content ~= "" and (el.opacity or 1) > 0 then
			metrics.texts += 1
		end
	end

	local backdrops: { [number]: boolean } = {}
	for _, el in elements do
		local shown = visibleRects[el.index]
		if
			shown ~= nil
			and el.interactive
			and el.active
			and canInteractMap[el.index]
			and not el.selectable
			and onScreen(el)
			and inside(roots[el.root].rect, shown, EDGE)
			and not hasMedia(el)
			and not hasChildMedia[el.index]
		then
			backdrops[el.index] = true
		end
	end
	if next(backdrops) ~= nil then
		for _, el in elements do
			if visibleRects[el.index] == nil then
				continue
			end
			for index in backdrops do
				if orderedAbove(roots, elements, elements[index], el) then
					if el.interactive and canInteractMap[el.index] and not backdrops[el.index] then
						add("action-covered", el, "an active backdrop covers the control: " .. elements[index].path)
					end
					visibleRects[el.index] = nil
					metrics.visible -= 1
					if el.interactive then
						metrics.interactive -= 1
					end
					if el.text ~= nil and el.text.content ~= "" and (el.opacity or 1) > 0 then
						metrics.texts -= 1
					end
					break
				end
			end
		end
	end

	local function behind(el: Element, cursor: Element): Element?
		local parent = cursor.parent
		if parent == nil then
			return nil
		end
		local x, y = el.rect.x + el.rect.width / 2, el.rect.y + el.rect.height / 2
		local found: Element? = nil
		for _, other in elements do
			if
				(other.zIndex < el.zIndex or (other.zIndex == el.zIndex and other.order < el.order))
				and other.background.transparency < 1
				and (other.opacity or 1) > 0
				and visibleRects[other.index] ~= nil
				and other.index ~= cursor.index
				and not ancestorOf(other.index, el)
				and ancestorOf(parent, other)
				and x >= other.rect.x
				and x <= other.rect.x + other.rect.width
				and y >= other.rect.y
				and y <= other.rect.y + other.rect.height
				and (
					found == nil
					or other.zIndex > found.zIndex
					or (other.zIndex == found.zIndex and other.order > found.order)
				)
			then
				found = other
			end
		end
		return found
	end

	local function project(el: Element, fg: Color?, fgAlpha: number): (Color?, Color?)
		local a = fgAlpha
		local r, g, b = if fg then fg.r * a else 0, if fg then fg.g * a else 0, if fg then fg.b * a else 0
		local function under(c: Color, amount: number)
			local k = amount * (1 - a)
			r += c.r * k
			g += c.g * k
			b += c.b * k
			a += k
		end
		local cursor: Element? = el
		while cursor ~= nil do
			if a < 1 and cursor.image ~= nil and cursor.image.transparency < 1 then
				return nil, nil
			end
			under(cursor.background.color, 1 - cursor.background.transparency)
			local go = 1 - (cursor.groupTransparency or 0)
			a, r, g, b = a * go, r * go, g * go, b * go
			local fill = if a < 1 then behind(el, cursor) else nil
			if fill ~= nil then
				if (fill.opacity or 1) < (cursor.opacity or 1) then
					return nil, nil
				end
				under(fill.background.color, 1 - fill.background.transparency)
			end
			cursor = if cursor.parent ~= nil then elements[cursor.parent] else nil
		end
		local root = roots[el.root]
		local op = if root ~= nil then root.opacity or 1 else 1
		local tail = 1 - a * op
		return { r = r * op, g = g * op, b = b * op }, { r = r * op + tail, g = g * op + tail, b = b * op + tail }
	end

	local typeSizes: { [number]: boolean }, spacing: { [number]: boolean } = {}, {}
	local function addSpacing(v: number?)
		if v ~= nil and v >= 1 then
			spacing[round(v)] = true
		end
	end

	local children: { [number]: { Element } }, interactive: { Element }, inks: { [number]: Rect } = {}, {}, {}
	for _, el in elements do
		local shown = visibleRects[el.index]
		if shown == nil then
			continue
		end
		if el.parent ~= nil then
			local list = children[el.parent]
			if list == nil then
				list = {}
				children[el.parent] = list
			end
			table.insert(list, el)
		end
		local screenSpace = onScreen(el)
		if el.interactive and screenSpace then
			table.insert(interactive, el)
		end
		local tv = el.text
		if tv ~= nil and tv.content ~= "" and tv.transparency < 1 and (el.opacity or 1) > 0 then
			local box, bw, bh = el.rect, tv.bounds.width, tv.bounds.height
			local ix = if tv.xAlignment == "Left"
				then box.x
				elseif tv.xAlignment == "Right" then box.x + box.width - bw
				else box.x + (box.width - bw) / 2
			local iy = if tv.yAlignment == "Top"
				then box.y
				elseif tv.yAlignment == "Bottom" then box.y + box.height - bh
				else box.y + (box.height - bh) / 2
			local inkRect = Dump.intersect({ x = ix, y = iy, width = bw, height = bh }, shown)
			if inkRect then
				inks[el.index] = inkRect
			end
			local overflows = not tv.scaled and (bw > box.width + EDGE or bh > box.height + EDGE)
			if (tv.fits == false and tv.truncate ~= nil and tv.truncate ~= "None") or overflows then
				add(
					"text-truncated",
					el,
					("text needs %dx%d but has %dx%d"):format(round(bw), round(bh), round(box.width), round(box.height)),
					bw - box.width
				)
			end
			local expected = Dump.intersect(box, el.scrollClip) or box
			if el.clip ~= nil and expected.width * expected.height > 0 and not inside(expected, el.clip, EDGE) then
				add("text-clipped", el, "an ancestor that clips its descendants cuts the text")
			end
			if not tv.scaled then
				typeSizes[round(tv.size)] = true
			end
			local ob, ow = project(el, nil, 0)
			local ib, iw = project(el, tv.color, 1 - tv.transparency)
			if ob == nil or ow == nil or ib == nil or iw == nil then
				metrics.contrastUnknown += 1
			elseif not (el.interactive and not canInteractMap[el.index]) then
				local lb, lw = ratio(ib, ob), ratio(iw, ow)
				local large = tv.size >= resolved.largeTextSize * dump.screen.scale
					or (tv.bold and tv.size >= resolved.largeBoldTextSize * dump.screen.scale)
				local req = if large then resolved.largeContrast else resolved.contrast
				local worst = math.min(lb, lw)
				if math.max(lb, lw) < req then
					add(
						"contrast-low",
						el,
						("contrast %.2f:1 is below %.1f:1"):format(worst, req),
						math.floor(worst * 100) / 100
					)
				elseif worst < req then
					metrics.contrastUnknown += 1
				end
			end
		end
		if screenSpace and (el.interactive or (tv ~= nil and tv.content ~= "")) then
			if not inside(shown, screenRect, EDGE) then
				add("offscreen", el, "the element extends past the screen edge")
			elseif
				not backdrops[el.index]
				and dump.screen.safeArea ~= nil
				and not inside(shown, dump.screen.safeArea, EDGE)
				and not (dump.screen.topbarSafeArea ~= nil and inside(shown, dump.screen.topbarSafeArea, EDGE))
			then
				add("outside-safe-area", el, "the element extends past the safe area")
			end
		end
		if el.interactive and screenSpace and resolved.touch then
			local minT, smaller = resolved.minTouchTarget * dump.screen.scale, math.min(el.rect.width, el.rect.height)
			if smaller < minT then
				add(
					"touch-target-small",
					el,
					("touch target %dx%d is below %d"):format(round(el.rect.width), round(el.rect.height), round(minT)),
					smaller
				)
			end
		end
		if el.interactive and el.focus ~= nil then
			local f = el.focus
			if resolved.gamepad and el.selectable and f.selectionImage == "hidden" then
				add("focus-hidden", el, "the selection image is invisible")
			end
			if
				resolved.pressFeedback
				and f.autoButtonColor == false
				and not f.hoverImage
				and not f.pressedImage
				and not f.stateStyled
			then
				add("press-feedback-missing", el, "the button shows no hover or press state")
			end
		end
		if el.padding ~= nil then
			addSpacing(el.padding.left)
			addSpacing(el.padding.top)
			addSpacing(el.padding.right)
			addSpacing(el.padding.bottom)
		end
		if el.layout ~= nil then
			addSpacing(el.layout.padding)
		end
	end

	for _, list in children do
		for i = 1, #list do
			local left = list[i].rect
			local nearestX, nearestY = math.huge, math.huge
			for j, other in list do
				if j ~= i then
					if other.rect.x >= left.x + left.width then
						nearestX = math.min(nearestX, other.rect.x)
					end
					if other.rect.y >= left.y + left.height then
						nearestY = math.min(nearestY, other.rect.y)
					end
				end
			end
			for j = 1, #list do
				if i == j then
					continue
				end
				local right = list[j].rect
				if
					math.min(left.y + left.height, right.y + right.height) - math.max(left.y, right.y)
					> 0.5 * math.min(left.height, right.height)
				then
					local gap = right.x - (left.x + left.width)
					if gap >= 1 and gap <= 128 and right.x == nearestX then
						addSpacing(gap)
					end
				end
				if
					math.min(left.x + left.width, right.x + right.width) - math.max(left.x, right.x)
					> 0.5 * math.min(left.width, right.width)
				then
					local gap = right.y - (left.y + left.height)
					if gap >= 1 and gap <= 128 and right.y == nearestY then
						addSpacing(gap)
					end
				end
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
				or visibleRects[right.index] == nil
				or ancestorOf(left.index, right)
				or ancestorOf(right.index, left)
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
				and canInteractMap[right.index]
				and not backdrops[right.index]
				and (right.background.transparency < 1 or (right.image ~= nil and right.image.transparency < 1))
			then
				other = visibleRects[right.index]
			end
			if other then
				local shared = Dump.intersect(textRect, other) or textRect
				if shared.width > EDGE and shared.height > EDGE then
					add("text-overlap", left, "text overlaps " .. right.path, shared.width * shared.height)
				end
			end
		end
	end
	for i = 1, #interactive do
		local left = interactive[i]
		local lr = visibleRects[left.index]
		if lr == nil then
			continue
		end
		for j = i + 1, #interactive do
			local right = interactive[j]
			local rr = visibleRects[right.index]
			if
				rr == nil
				or left.root ~= right.root
				or ancestorOf(left.index, right)
				or ancestorOf(right.index, left)
			then
				continue
			end
			if inside(lr, rr, EDGE) or inside(rr, lr, EDGE) then
				continue
			end
			local shared = Dump.intersect(lr, rr) or lr
			if shared.width > EDGE and shared.height > EDGE then
				add(
					"interactive-overlap",
					right,
					("overlaps %s by %dx%d"):format(left.path, round(shared.width), round(shared.height)),
					shared.width * shared.height
				)
			end
		end
	end

	if resolved.gamepad then
		local nodes: { Element }, isNode: { [number]: boolean } = {}, {}
		for _, el in elements do
			if
				backdrops[el.index]
				or visibleRects[el.index] == nil
				or not onScreen(el)
				or not canInteractMap[el.index]
			then
				continue
			end
			if el.selectable then
				table.insert(nodes, el)
				isNode[el.index] = true
				if el.interactive then
					metrics.selectable += 1
				end
			elseif el.interactive then
				add("gamepad-unreachable", el, "the control is not selectable")
			end
		end
		local function groupOf(el: Element): Element?
			local cur: Element? = el
			while cur ~= nil do
				if cur.selectionGroup then
					return cur
				end
				cur = if cur.parent ~= nil then elements[cur.parent] else nil
			end
			return nil
		end
		local function geometric(from: Element, dir: string): Element?
			local fx, fy = from.rect.x + from.rect.width / 2, from.rect.y + from.rect.height / 2
			local group = groupOf(from)
			local bounded = group ~= nil and table.find(group.stops, dir) ~= nil
			local bestScore, best: Element? = math.huge, nil
			for _, c in nodes do
				if c == from or (bounded and group ~= nil and not ancestorOf(group.index, c)) then
					continue
				end
				local x, y = c.rect.x + c.rect.width / 2, c.rect.y + c.rect.height / 2
				local primary = if dir == "up"
					then fy - y
					elseif dir == "down" then y - fy
					elseif dir == "left" then fx - x
					else x - fx
				local cross = if dir == "up" or dir == "down" then math.abs(x - fx) else math.abs(y - fy)
				if primary > EDGE then
					local score = primary + 2 * cross
					if score < bestScore or (score == bestScore and best ~= nil and c.index < best.index) then
						bestScore, best = score, c
					end
				end
			end
			return best
		end
		if #nodes > 0 then
			local start: Element = nodes[1]
			if dump.selected ~= nil and isNode[dump.selected] then
				start = elements[dump.selected]
			else
				for _, node in nodes do
					if
						node.rect.y < start.rect.y - EDGE
						or (math.abs(node.rect.y - start.rect.y) <= EDGE and node.rect.x < start.rect.x)
					then
						start = node
					end
				end
			end
			local reached: { [number]: boolean }, queue: { Element }, head = { [start.index] = true }, { start }, 1
			while head <= #queue do
				local cur = queue[head]
				head += 1
				for _, dir in Dump.DIRECTIONS do
					local target: Element?, explicit: Link? = nil, nil
					for _, link in cur.next do
						if link.direction == dir then
							explicit = link
						end
					end
					if explicit ~= nil then
						if explicit.index ~= nil and isNode[explicit.index] then
							target = elements[explicit.index]
						end
					else
						target = geometric(cur, dir)
					end
					if target ~= nil and not reached[target.index] then
						reached[target.index] = true
						table.insert(queue, target)
					end
				end
			end
			for _, node in nodes do
				if not node.interactive then
					continue
				end
				if reached[node.index] then
					metrics.reachable += 1
				else
					add("gamepad-unreachable", node, "no selection path reaches the control")
				end
			end
		end
		for _, el in elements do
			if visibleRects[el.index] == nil then
				continue
			end
			for _, link in el.next do
				if link.index == nil or not isNode[link.index] then
					add(
						"selection-link-broken",
						el,
						("NextSelection%s names %s, which is not a visible selectable control"):format(
							string.upper(string.sub(link.direction, 1, 1)) .. string.sub(link.direction, 2),
							link.path
						)
					)
				end
			end
		end
	end

	local function checkScale(set: { [number]: boolean }, limit: number, rule: string, label: string): number
		local values: { number } = {}
		for v in set do
			table.insert(values, v)
		end
		table.sort(values)
		for i = limit + 1, #values do
			add(rule, nil, ("%d distinct %s exceed %d"):format(#values, label, limit), values[i])
		end
		return #values
	end
	metrics.typeSizes = checkScale(typeSizes, resolved.maxTypeSizes, "type-scale", "text sizes")
	metrics.spacingValues = checkScale(spacing, resolved.maxSpacingValues, "spacing-scale", "spacing values")
	if dump.instances > resolved.maxInstances then
		add(
			"instance-count",
			nil,
			("%d interface instances exceed %d"):format(dump.instances, resolved.maxInstances),
			dump.instances
		)
	end

	local rules: { [string]: RuleSummary }, totalPenalty = {}, 0
	for rule, count in counts do
		local penalty = math.min(resolved.ruleCap, penalties[rule])
		totalPenalty += penalty
		rules[rule] = { count = count, severity = RULES[rule], penalty = penalty }
	end
	table.sort(violations, function(a: Violation, b: Violation)
		if RANK[a.severity] ~= RANK[b.severity] then
			return RANK[a.severity] < RANK[b.severity]
		end
		return if a.rule ~= b.rule then a.rule < b.rule else a.path < b.path
	end)
	local keptCount = math.min(#violations, resolved.maxViolations)
	local kept: { Violation } = {}
	table.move(violations, 1, keptCount, 1, kept)
	return {
		schemaVersion = Dump.SCHEMA_VERSION,
		score = math.max(0, math.floor((100 - totalPenalty) * 10 + 0.5) / 10),
		device = dump.screen.device,
		rules = rules,
		violations = kept,
		omitted = #violations - #kept,
		metrics = metrics,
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
	isAbove = isAbove,
}
