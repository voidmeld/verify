--!strict

local Environment = require "./environment"
local Values = require "./ui-values"

type Instance = Environment.Instance
export type Rectangle = {
	x: number,
	y: number,
	width: number,
	height: number,
	scale: number,
	flexWidth: number?,
	flexHeight: number?,
	naturalWidth: number?,
	naturalHeight: number?,
	roomWidth: number?,
	roomHeight: number?,
}
export type Item = { object: Instance, rectangle: Rectangle, index: number }
export type Result = { items: { Item }, width: number, height: number }
type Flex = { basis: number, value: number, grow: number, shrink: number, minimum: number, maximum: number }

local function byOrder(order: string, read: (Instance, string) -> unknown): (Item, Item) -> boolean
	local function numeric(item: Item): number
		local value = read(item.object, "LayoutOrder")
		return if type(value) == "number" then value else 0
	end
	return function(left: Item, right: Item): boolean
		if order == "LayoutOrder" then
			local a, b = numeric(left), numeric(right)
			return if a == b then left.index < right.index else a < b
		end
		local a, b = tostring(left.object.Name), tostring(right.object.Name)
		return if a == b then left.index < right.index else a < b
	end
end

local function spread(flex: string, count: number, room: number): (number?, number)
	local spaces = if flex == "SpaceBetween"
		then count - 1
		elseif flex == "SpaceAround" then count
		elseif flex == "SpaceEvenly" then count + 1
		else nil
	if spaces == nil then
		return nil, 0
	end
	local gap = if spaces > 0 then room / spaces else 0
	return gap, if flex == "SpaceAround" then gap / 2 elseif flex == "SpaceEvenly" then gap else 0
end

local function alignment(value: string, available: number, used: number): number
	return if value == "Center"
		then (available - used) / 2
		elseif value == "Right" or value == "Bottom" or value == "End" then available - used
		else 0
end

local function distribute(items: { Flex }, available: number): boolean
	local total, active: { Flex } = 0, table.clone(items)
	for _, item in items do
		total += item.value
	end
	local growing, changed = available > total, false
	while #active > 0 do
		local remaining, weight = available, 0
		for _, item in items do
			remaining -= item.value
		end
		for _, item in active do
			weight += if growing then item.grow else item.shrink * item.basis
		end
		if weight == 0 or math.abs(remaining) < 0.000001 then
			break
		end
		local clamped = false
		for i = #active, 1, -1 do
			local item = active[i]
			local value = item.value + remaining * (if growing then item.grow else item.shrink * item.basis) / weight
			local bounded = math.clamp(value, item.minimum, item.maximum)
			if bounded ~= value then
				changed = changed or bounded ~= item.value
				item.value = bounded
				table.remove(active, i)
				clamped = true
			end
		end
		if not clamped then
			for _, item in active do
				local value = item.value
					+ remaining * (if growing then item.grow else item.shrink * item.basis) / weight
				changed = changed or value ~= item.value
				item.value = value
			end
			break
		end
	end
	return changed
end

local function heightFollowsWidth(object: Instance, read: (Instance, string) -> unknown): boolean
	if
		(object:IsA "TextLabel" or object:IsA "TextButton" or object:IsA "TextBox")
		and read(object, "TextWrapped") ~= true
		and object:FindFirstChildWhichIsA "GuiObject" == nil
	then
		return false
	end
	local auto = tostring(read(object, "AutomaticSize")):match "([^%.]+)$"
	return auto == "Y" or auto == "XY"
end

local function measure(
	list: Instance,
	content: Rectangle,
	read: (Instance, string) -> unknown,
	size: (Instance, Rectangle) -> Rectangle,
	reflow: ((Instance, Rectangle, number) -> Rectangle)?
): Result
	local function enum(object: Instance, property: string, fallback: string): string
		local value = read(object, property)
		return if value == nil then fallback else tostring(value):match "([^%.]+)$" or fallback
	end
	local function num(object: Instance, property: string): number
		local value = read(object, property)
		return if type(value) == "number" then value else 0
	end
	local function bounds(object: Instance, horiz: boolean): (number, number)
		local constraint = object:FindFirstChildWhichIsA "UISizeConstraint"
		if constraint == nil then
			return 0, math.huge
		end
		local mn, mx = Values.vector(read(constraint, "MinSize")), Values.vector(read(constraint, "MaxSize"))
		return (if horiz then mn.X else mn.Y) * content.scale, (if horiz then mx.X else mx.Y) * content.scale
	end
	local horizontal = enum(list, "FillDirection", "Vertical") == "Horizontal"
	local function oriented(first: number, second: number): (number, number)
		if horizontal then
			return first, second
		end
		return second, first
	end
	local crossFlex = enum(list, if horizontal then "VerticalFlex" else "HorizontalFlex", "None")
	local listAlign = enum(list, "ItemLineAlignment", "Automatic")
	local wrapped = read(list, "Wraps") == true
	local function lineAlignOf(flexItem: Instance?): string
		local align = if flexItem then enum(flexItem, "ItemLineAlignment", "Automatic") else "Automatic"
		return if align == "Automatic" then listAlign else align
	end
	local items: { Item } = {}
	for index, child in assert(list.Parent):GetChildren() do
		if child:IsA "GuiObject" and read(child, "Visible") ~= false then
			local align = lineAlignOf(child:FindFirstChildWhichIsA "UIFlexItem")
			local rect: Rectangle
			if
				not horizontal
				and not wrapped
				and crossFlex == "Fill"
				and reflow
				and (align == "Automatic" or align == "Stretch")
			then
				local mn, mx = bounds(child, true)
				rect = reflow(child, content, math.clamp(content.width, mn, mx))
			else
				rect = size(child, content)
			end
			table.insert(items, { object = child, rectangle = rect, index = index })
		end
	end
	table.sort(items, byOrder(enum(list, "SortOrder", "Name"), read))
	local mainFlex = enum(list, if horizontal then "HorizontalFlex" else "VerticalFlex", "None")
	local mainAlignment = enum(
		list,
		if horizontal then "HorizontalAlignment" else "VerticalAlignment",
		if horizontal then "Left" else "Top"
	)
	local crossAlignment = enum(
		list,
		if horizontal then "VerticalAlignment" else "HorizontalAlignment",
		if horizontal then "Top" else "Left"
	)
	local available, availableCross = oriented(content.width, content.height)
	local padding = Values.dimension(read(list, "Padding"))
	local gap = padding.Scale * available + padding.Offset * content.scale
	local crossGap = padding.Scale * availableCross + padding.Offset * content.scale
	local flexAvailable = (if horizontal then content.flexWidth else content.flexHeight) or available
	local function preferredCross(item: Item): number
		local dims = Values.dimensions(read(item.object, "Size"))
		local unit = if horizontal then dims.Y else dims.X
		local factor = if content.scale == 0 then 0 else item.rectangle.scale / content.scale
		local mn, mx = bounds(item.object, not horizontal)
		return math.clamp(unit.Scale * availableCross + unit.Offset * content.scale, mn, mx) * factor
	end
	local function aspectSize(object: Instance, main: number, cross: number, scale: number): (number, number)
		local aspect = object:FindFirstChildWhichIsA "UIAspectRatioConstraint"
		if aspect == nil then
			return main, cross
		end
		local ratio = num(aspect, "AspectRatio")
		ratio = if horizontal then ratio else 1 / ratio
		local factor = if content.scale == 0 then 0 else scale / content.scale
		local maxMain, maxCross = available * factor, availableCross * factor
		if enum(aspect, "AspectType", "FitWithinMaxSize") == "FitWithinMaxSize" then
			main = math.min(main, cross * ratio)
		elseif (enum(aspect, "DominantAxis", "Width") == "Width") == horizontal then
			main = math.min(main, maxMain, maxCross * ratio)
		else
			cross = math.min(cross, maxCross, maxMain / ratio)
			main = cross * ratio
		end
		return main, main / ratio
	end
	local function dominatesMain(aspect: Instance): boolean?
		if enum(aspect, "AspectType", "FitWithinMaxSize") ~= "ScaleWithParentSize" then
			return nil
		end
		return (enum(aspect, "DominantAxis", "Width") == "Width") == horizontal
	end
	local function ratio(child: Instance?, mode: string, side: string): number
		return if mode == "Fill" or mode == side
			then 1
			elseif mode == "Custom" and child then num(child, side .. "Ratio")
			else 0
	end
	local function measureLine(lineItems: { Item }, lineAvailCross: number): (number, number)
		local lineGap, gaps = gap, math.max(0, #lineItems - 1) * gap
		local flex: { Flex }, cross = {}, 0
		local enabled = mainFlex ~= "None" or crossFlex ~= "None" or listAlign ~= "Automatic" or wrapped
		for _, item in lineItems do
			cross = math.max(cross, if horizontal then item.rectangle.height else item.rectangle.width)
		end
		local line = if crossFlex == "Fill" then lineAvailCross else cross
		for i, item in lineItems do
			local basis = if horizontal then item.rectangle.width else item.rectangle.height
			local child = item.object:FindFirstChildWhichIsA "UIFlexItem"
			enabled = enabled or child ~= nil
			local mode = if child then enum(child, "FlexMode", "None") elseif mainFlex == "Fill" then "Fill" else "None"
			local mn, mx = bounds(item.object, horizontal)
			local aspect = item.object:FindFirstChildWhichIsA "UIAspectRatioConstraint"
			if aspect then
				local align = lineAlignOf(child)
				local extent, maxMain = preferredCross(item), math.huge
				if align == "Stretch" or (align == "Automatic" and crossFlex == "Fill") then
					extent = line
					maxMain = if content.scale == 0 then 0 else available * item.rectangle.scale / content.scale
					basis = math.clamp((aspectSize(item.object, maxMain, extent, item.rectangle.scale)), mn, mx)
				end
				local limit = aspectSize(item.object, maxMain, extent, item.rectangle.scale)
				if dominatesMain(aspect) == false then
					mn, mx, basis = limit, limit, limit
				else
					mx = math.min(mx, limit)
					mn = math.min(mn, mx)
				end
			end
			flex[i] = {
				basis = basis,
				value = basis,
				minimum = mn,
				maximum = mx,
				grow = ratio(child, mode, "Grow"),
				shrink = ratio(child, mode, "Shrink"),
			}
		end
		local changed = distribute(flex, flexAvailable - gaps)
		if horizontal and reflow then
			local reflowed = false
			for i, item in lineItems do
				if flex[i].value ~= flex[i].basis and heightFollowsWidth(item.object, read) then
					local measured = reflow(item.object, content, flex[i].value)
					item.rectangle = table.clone(item.rectangle)
					item.rectangle.height = measured.height
					reflowed = true
				end
			end
			if reflowed and crossFlex ~= "Fill" then
				line = 0
				for _, item in lineItems do
					line = math.max(line, item.rectangle.height)
				end
			end
		end
		local main = gaps
		for _, item in flex do
			main += item.value
		end
		local cursor = alignment(mainAlignment, available, main)
		local spreadGap, spreadStart = spread(mainFlex, #lineItems, math.max(0, available - main + gaps))
		if spreadGap and not changed and #lineItems > 0 then
			if main > available then
				cursor = if mainFlex == "SpaceBetween" then 0 else (available - main) / 2
			else
				lineGap, cursor = spreadGap, spreadStart
			end
		end
		local alignments: { string } = {}
		for i, item in lineItems do
			local rect = item.rectangle
			local aspect = item.object:FindFirstChildWhichIsA "UIAspectRatioConstraint"
			local extent = if aspect then preferredCross(item) elseif horizontal then rect.height else rect.width
			local align = lineAlignOf(item.object:FindFirstChildWhichIsA "UIFlexItem")
			if align == "Automatic" then
				align = if crossFlex == "Fill" then "Stretch" else crossAlignment
			end
			if align == "Stretch" then
				extent = line
			end
			local mainExtent
			mainExtent, extent = aspectSize(item.object, flex[i].value, extent, rect.scale)
			if align == "Stretch" and not (aspect and dominatesMain(aspect)) then
				local mn, mx = bounds(item.object, not horizontal)
				extent = math.clamp(extent, mn, mx)
			end
			rect.width, rect.height = oriented(mainExtent, extent)
			alignments[i] = align
			if crossFlex ~= "Fill" then
				line = math.max(line, extent)
			end
		end
		local lineOffset = if wrapped or crossFlex == "SpaceBetween"
			then 0
			elseif crossFlex == "SpaceAround" or crossFlex == "SpaceEvenly" then (lineAvailCross - line) / 2
			else alignment(crossAlignment, lineAvailCross, line)
		for i, item in lineItems do
			local rect = item.rectangle
			local extent = if horizontal then rect.height else rect.width
			local offset = if enabled
				then lineOffset + alignment(alignments[i], line, extent)
				else alignment(crossAlignment, lineAvailCross, extent)
			local offsetX, offsetY = oriented(cursor, offset)
			rect.x, rect.y = content.x + offsetX, content.y + offsetY
			cursor += flex[i].value + lineGap
		end
		return main, line
	end
	if not wrapped then
		local main, cross = measureLine(items, availableCross)
		local width, height = oriented(main, cross)
		return { items = items, width = width, height = height }
	end
	type Line = { items: { Item }, main: number, cross: number }
	local lines: { Line }, current: Line = {}, { items = {}, main = 0, cross = 0 }
	for _, item in items do
		local aspect = item.object:FindFirstChildWhichIsA "UIAspectRatioConstraint"
		local align = lineAlignOf(item.object:FindFirstChildWhichIsA "UIFlexItem")
		if
			aspect
			and dominatesMain(aspect)
			and (align == "Stretch" or (align == "Automatic" and crossFlex == "Fill"))
		then
			local main = aspectSize(item.object, math.huge, availableCross, item.rectangle.scale)
			local mn, mx = bounds(item.object, horizontal)
			item.rectangle.width, item.rectangle.height =
				oriented(aspectSize(item.object, math.clamp(main, mn, mx), availableCross, item.rectangle.scale))
		end
		local main, cross = oriented(item.rectangle.width, item.rectangle.height)
		if #current.items > 0 and current.main + gap + main > available then
			table.insert(lines, current)
			current = { items = {}, main = 0, cross = 0 }
		end
		current.main += (if #current.items > 0 then gap else 0) + main
		current.cross = math.max(current.cross, cross)
		table.insert(current.items, item)
	end
	if #current.items > 0 then
		table.insert(lines, current)
	end
	local total = math.max(0, #lines - 1) * crossGap
	for _, line in lines do
		total += line.cross
	end
	local extra, main = math.max(0, availableCross - total), 0
	total = math.max(0, #lines - 1) * crossGap
	for _, line in lines do
		local mMain, mCross =
			measureLine(line.items, line.cross + (if crossFlex == "Fill" and #lines > 0 then extra / #lines else 0))
		line.cross = mCross
		main = math.max(main, mMain)
		total += mCross
	end
	extra = math.max(0, availableCross - total)
	local cursor, lineGap = alignment(crossAlignment, availableCross, total), crossGap
	local spreadGap, spreadStart = spread(crossFlex, #lines, extra + math.max(0, #lines - 1) * crossGap)
	if spreadGap then
		lineGap, cursor = spreadGap, spreadStart
	elseif crossFlex == "Fill" then
		cursor = 0
	end
	for _, line in lines do
		for _, item in line.items do
			local offsetX, offsetY = oriented(0, cursor)
			item.rectangle.x += offsetX
			item.rectangle.y += offsetY
		end
		cursor += line.cross + lineGap
	end
	local width, height = oriented(main, total)
	return { items = items, width = width, height = height }
end

return table.freeze { measure = measure, byOrder = byOrder, alignment = alignment }
