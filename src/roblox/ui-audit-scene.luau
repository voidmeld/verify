--!strict

local Dump = require "./ui-audit-dump"

type Rect = Dump.Rect
type Color = Dump.Color
type Element = Dump.Element
export type Scene = {
	read elements: { Element },
	read shown: { [number]: Rect? },
	read interactable: { [number]: boolean },
	read backdrops: { [number]: boolean },
	read covered: { { element: Element, by: Element } },
	read onScreen: (Element) -> boolean,
	read related: (Element, Element) -> boolean,
	read ancestorOf: (candidate: number, Element) -> boolean,
	read project: (Element, foreground: Color?, alpha: number) -> (Color?, Color?),
}

local EDGE = 1

local function inside(v: Rect, b: Rect): boolean
	return v.x >= b.x - EDGE
		and v.y >= b.y - EDGE
		and v.x + v.width <= b.x + b.width + EDGE
		and v.y + v.height <= b.y + b.height + EDGE
end

local function rootsOf(dump: Dump.Dump): { [number]: Dump.Root }
	local roots: { [number]: Dump.Root } = {}
	for _, root in dump.roots do
		roots[root.index] = root
	end
	return roots
end

local function lineage(elements: { Element }, element: Element): { Element }
	local line, parent = { element }, element.parent
	while parent do
		table.insert(line, elements[parent])
		parent = elements[parent].parent
	end
	return line
end

local function drawnAfter(left: Element, right: Element): boolean
	return if left.zIndex ~= right.zIndex then left.zIndex > right.zIndex else left.order > right.order
end

local function orderedAbove(
	roots: { [number]: Dump.Root },
	elements: { Element },
	left: Element,
	right: Element
): boolean
	if left.root ~= right.root then
		return (roots[left.root].displayOrder or 0) > (roots[right.root].displayOrder or 0)
	end
	if roots[left.root].zIndexBehavior == "Global" then
		return drawnAfter(left, right)
	end
	local leftLine, rightLine = lineage(elements, left), lineage(elements, right)
	for depth = 0, math.min(#leftLine, #rightLine) - 1 do
		local a, b = leftLine[#leftLine - depth], rightLine[#rightLine - depth]
		if a.index ~= b.index then
			return drawnAfter(a, b)
		end
	end
	return false
end

local function isAbove(dump: Dump.Dump, left: Element, right: Element): boolean
	return orderedAbove(rootsOf(dump), dump.elements, left, right)
end

local function hasMedia(el: Element): boolean
	return (el.text ~= nil and el.text.content ~= "") or (el.image ~= nil and el.image.transparency < 1)
end

local function create(dump: Dump.Dump): Scene
	local roots, elements = rootsOf(dump), dump.elements
	local shown: { [number]: Rect? }, interactable: { [number]: boolean } = {}, {}
	local hasChildMedia: { [number]: boolean }, backdrops: { [number]: boolean } = {}, {}
	local covered: { { element: Element, by: Element } } = {}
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
		interactable[el.index] = el.interactable and (el.parent == nil or interactable[el.parent] == true)
		if el.visible and hasMedia(el) then
			local parent = el.parent
			while parent ~= nil and not hasChildMedia[parent] do
				hasChildMedia[parent] = true
				parent = elements[parent].parent
			end
		end
		local root = roots[el.root]
		if el.visible and (root == nil or root.enabled) then
			local rect = Dump.intersect(Dump.intersect(el.rect, el.clip), el.scrollClip) or el.rect
			shown[el.index] = if rect.width * rect.height > 0 then rect else nil
		end
	end
	for _, el in elements do
		local rect = shown[el.index]
		if
			rect ~= nil
			and el.interactive
			and el.active
			and interactable[el.index]
			and not el.selectable
			and onScreen(el)
			and inside(roots[el.root].rect, rect)
			and not hasMedia(el)
			and not hasChildMedia[el.index]
		then
			backdrops[el.index] = true
		end
	end
	for _, el in elements do
		for index in backdrops do
			if shown[el.index] ~= nil and orderedAbove(roots, elements, elements[index], el) then
				if el.interactive and interactable[el.index] and not backdrops[el.index] then
					table.insert(covered, { element = el, by = elements[index] })
				end
				shown[el.index] = nil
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
				drawnAfter(el, other)
				and other.background.transparency < 1
				and (other.opacity or 1) > 0
				and shown[other.index] ~= nil
				and other.index ~= cursor.index
				and not ancestorOf(other.index, el)
				and ancestorOf(parent, other)
				and x >= other.rect.x
				and x <= other.rect.x + other.rect.width
				and y >= other.rect.y
				and y <= other.rect.y + other.rect.height
				and (found == nil or drawnAfter(other, found))
			then
				found = other
			end
		end
		return found
	end

	local function project(el: Element, fg: Color?, fgAlpha: number): (Color?, Color?)
		local a = fgAlpha
		local r, g, b = if fg then fg.r * a else 0, if fg then fg.g * a else 0, if fg then fg.b * a else 0
		local function under(background: { color: Color, transparency: number })
			local k = (1 - background.transparency) * (1 - a)
			r += background.color.r * k
			g += background.color.g * k
			b += background.color.b * k
			a += k
		end
		local cursor: Element? = el
		while cursor ~= nil do
			if a < 1 and cursor.image ~= nil and cursor.image.transparency < 1 then
				return nil, nil
			end
			under(cursor.background)
			local group = 1 - (cursor.groupTransparency or 0)
			a, r, g, b = a * group, r * group, g * group, b * group
			local fill = if a < 1 then behind(el, cursor) else nil
			if fill ~= nil then
				if (fill.opacity or 1) < (cursor.opacity or 1) then
					return nil, nil
				end
				under(fill.background)
			end
			cursor = if cursor.parent ~= nil then elements[cursor.parent] else nil
		end
		local root = roots[el.root]
		local op = if root ~= nil then root.opacity or 1 else 1
		local tail = 1 - a * op
		return { r = r * op, g = g * op, b = b * op }, { r = r * op + tail, g = g * op + tail, b = b * op + tail }
	end

	return {
		elements = elements,
		shown = shown,
		interactable = interactable,
		backdrops = backdrops,
		covered = covered,
		onScreen = onScreen,
		related = function(left: Element, right: Element): boolean
			return ancestorOf(left.index, right) or ancestorOf(right.index, left)
		end,
		ancestorOf = ancestorOf,
		project = project,
	}
end

return { create = create, inside = inside, isAbove = isAbove, EDGE = EDGE }
