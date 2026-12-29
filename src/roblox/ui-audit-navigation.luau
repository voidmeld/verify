--!strict

local Dump = require "./ui-audit-dump"
local Scene = require "./ui-audit-scene"

type Element = Dump.Element
type Add = (rule: string, path: string, detail: string, value: number?) -> ()

local EDGE = Scene.EDGE
local STEPS: { [string]: { x: number, y: number } } =
	{ up = { x = 0, y = -1 }, down = { x = 0, y = 1 }, left = { x = -1, y = 0 }, right = { x = 1, y = 0 } }

local function center(el: Element): (number, number)
	return el.rect.x + el.rect.width / 2, el.rect.y + el.rect.height / 2
end

local function audit(scene: Scene.Scene, selected: number?, add: Add): (number, number)
	local elements, selectable, reachable = scene.elements, 0, 0
	local nodes: { Element }, isNode: { [number]: boolean } = {}, {}
	for _, el in elements do
		if
			scene.backdrops[el.index]
			or scene.shown[el.index] == nil
			or not scene.onScreen(el)
			or not scene.interactable[el.index]
		then
			continue
		end
		if el.selectable then
			table.insert(nodes, el)
			isNode[el.index] = true
			selectable += if el.interactive then 1 else 0
		elseif el.interactive then
			add("gamepad-unreachable", el.path, "the control is not selectable")
		end
	end
	local function boundary(from: Element, direction: string): Element?
		local cursor: Element? = from
		while cursor ~= nil do
			if cursor.selectionGroup then
				return if table.find(cursor.stops, direction) then cursor else nil
			end
			cursor = if cursor.parent ~= nil then elements[cursor.parent] else nil
		end
		return nil
	end
	local function nearest(from: Element, direction: string): Element?
		local fromX, fromY = center(from)
		local step, group = STEPS[direction], boundary(from, direction)
		local bestScore, best: Element? = math.huge, nil
		for _, node in nodes do
			if node == from or (group ~= nil and not scene.ancestorOf(group.index, node)) then
				continue
			end
			local x, y = center(node)
			local primary = (x - fromX) * step.x + (y - fromY) * step.y
			local cross = math.abs(if step.x == 0 then x - fromX else y - fromY)
			local score = primary + 2 * cross
			if
				primary > EDGE
				and (score < bestScore or (score == bestScore and best ~= nil and node.index < best.index))
			then
				bestScore, best = score, node
			end
		end
		return best
	end
	local function neighbour(from: Element, direction: string): Element?
		local explicit: Dump.Link? = nil
		for _, link in from.next do
			explicit = if link.direction == direction then link else explicit
		end
		if explicit == nil then
			return nearest(from, direction)
		end
		return if explicit.index ~= nil and isNode[explicit.index] then elements[explicit.index] else nil
	end
	local start: Element? = if selected ~= nil and isNode[selected] then elements[selected] else nil
	if start == nil then
		for _, node in nodes do
			if
				start == nil
				or node.rect.y < start.rect.y - EDGE
				or (math.abs(node.rect.y - start.rect.y) <= EDGE and node.rect.x < start.rect.x)
			then
				start = node
			end
		end
	end
	local reached: { [number]: boolean }, queue: { Element }, head = {}, {}, 1
	if start ~= nil then
		reached[start.index] = true
		table.insert(queue, start)
	end
	while head <= #queue do
		local node = queue[head]
		head += 1
		for _, direction in Dump.DIRECTIONS do
			local target = neighbour(node, direction)
			if target ~= nil and not reached[target.index] then
				reached[target.index] = true
				table.insert(queue, target)
			end
		end
	end
	for _, node in nodes do
		if node.interactive and reached[node.index] then
			reachable += 1
		elseif node.interactive then
			add("gamepad-unreachable", node.path, "no selection path reaches the control")
		end
	end
	for _, el in elements do
		for _, link in el.next do
			if scene.shown[el.index] ~= nil and (link.index == nil or not isNode[link.index]) then
				local name = string.upper(string.sub(link.direction, 1, 1)) .. string.sub(link.direction, 2)
				add(
					"selection-link-broken",
					el.path,
					`NextSelection{name} names {link.path}, which is not a visible selectable control`
				)
			end
		end
	end
	return selectable, reachable
end

return { audit = audit }
