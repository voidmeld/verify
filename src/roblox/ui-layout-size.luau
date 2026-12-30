--!strict

local Environment = require "./environment"
local Grid = require "./ui-grid-layout"
local List = require "./ui-list-layout"
local Float = require "./datatypes/float"
local Values = require "./ui-values"
local Reading = require "./ui-layout-reader"
local Text = require "./ui-layout-text"

type Instance = Reading.Instance
type Rectangle = Reading.Rectangle
type Basis = { width: number, height: number }
type BasisWrite = { object: Instance, value: Basis? }
type Known = { parent: Rectangle, override: number?, value: Rectangle, writes: { BasisWrite } }
type Kept = { stamp: number, epoch: number, entries: { Known } }
export type Sizing = {
	read size: (Instance, Rectangle) -> Rectangle,
	read list: (Instance, Rectangle, sizeOf: ((Instance, Rectangle) -> Rectangle)?) -> List.Result,
	read basisOf: (Instance) -> Basis?,
	read remembering: (body: () -> ()) -> (),
}

local isText, refuseIf, unsupported = Reading.isText, Reading.refuseIf, Reading.unsupported

local function naturalExtent(extent: number, padding: number, scale: number, maximum: number): number
	local factor = Float.f32(scale)
	local natural = if factor == 0 then 0 else Float.f32(Float.f32(extent / factor) + Float.f32(padding / scale))
	return math.min(natural, maximum)
end

local function recall(entries: { Known }?, parent: Rectangle, override: number?): Known?
	for _, entry in entries or {} do
		local asked = entry.parent
		if
			asked.width == parent.width
			and asked.height == parent.height
			and asked.scale == parent.scale
			and asked.roomWidth == parent.roomWidth
			and asked.roomHeight == parent.roomHeight
			and entry.override == override
		then
			return entry
		end
	end
	return nil
end

local function create(environment: Environment.Environment, reader: Reading.Reader, textBounds: Text.Bounds): Sizing
	local read, enum, num = reader.read, reader.enum, reader.num
	local childWhichIsA = environment.childWhichIsA
	local bases = Values.weak<<Instance, Basis>>()
	local keptSizes = Values.weak<<Instance, Kept>>()
	local measurements: { [Instance]: { Known } }? = nil
	local basisWrites: { BasisWrite } = {}
	local function writeBasis(write: BasisWrite)
		bases[write.object] = write.value
		if measurements then
			table.insert(basisWrites, write)
		end
	end

	local size: (Instance, Rectangle, number?) -> Rectangle
	local function measuredSize(object: Instance, parent: Rectangle): Rectangle
		return size(object, parent, nil)
	end
	local function measureList(
		list: Instance,
		content: Rectangle,
		sizeOf: ((Instance, Rectangle) -> Rectangle)?
	): List.Result
		return List.measure(list, content, read, sizeOf or measuredSize, size)
	end

	local function authoredRectangle(object: Instance, parent: Rectangle, widthOverride: number?): (Rectangle, number)
		local authored = Values.dimensions(read(object, "Size"))
		local modifier = childWhichIsA(object, "UIScale")
		local scale = parent.scale * (if modifier then num(modifier, "Scale", 1) else 1)
		local sizeConstraint = enum(object, "SizeConstraint", "RelativeXY")
		local function authoredExtent(unit: Values.Dimension, across: number, grows: boolean): number
			local extent = Reading.dimension(unit, across, parent.scale)
			return if grows then math.max(extent, unit.Scale * across) else extent
		end
		local autoX, autoY = reader.growth(object)
		local width =
			authoredExtent(authored.X, if sizeConstraint == "RelativeYY" then parent.height else parent.width, autoX)
		local height =
			authoredExtent(authored.Y, if sizeConstraint == "RelativeXX" then parent.width else parent.height, autoY)
		local constraint = childWhichIsA(object, "UISizeConstraint")
		if constraint then
			local minimum = Values.vector(read(constraint, "MinSize"))
			local maximum = Values.vector(read(constraint, "MaxSize"))
			width = math.clamp(width, minimum.X * parent.scale, maximum.X * parent.scale)
			height = math.clamp(height, minimum.Y * parent.scale, maximum.Y * parent.scale)
		end
		local factor = if parent.scale == 0 then 0 else scale / parent.scale
		width = if widthOverride ~= nil then widthOverride else width * factor
		height *= factor
		local aspect = childWhichIsA(object, "UIAspectRatioConstraint")
		if aspect then
			local ratio = num(aspect, "AspectRatio", 1)
			refuseIf(ratio <= 0 or ratio >= math.huge, aspect, "invalid aspect ratio")
			if enum(aspect, "AspectType", "FitWithinMaxSize") == "FitWithinMaxSize" then
				if math.abs(width) > math.abs(height) * ratio then
					width = height * ratio
				end
				height = width / ratio
			elseif enum(aspect, "DominantAxis", "Width") == "Width" then
				width = math.min(width, parent.width * factor, parent.height * ratio * factor)
				height = width / ratio
			else
				height = math.min(height, parent.height * factor, parent.width / ratio * factor)
				width = height * ratio
			end
		end
		return { x = 0, y = 0, width = width, height = height, scale = scale }, factor
	end

	local function firstSize(child: Instance, frame: Rectangle, alongX: boolean, alongY: boolean): Rectangle
		local authored = Values.dimensions(read(child, "Size"))
		local growsX, growsY = reader.growth(child)
		local relativeX, relativeY = alongX and authored.X.Scale ~= 0, alongY and authored.Y.Scale ~= 0
		if not isText(child) then
			local reference = table.clone(frame)
			reference.width = if relativeX and growsX then 0 else frame.width
			reference.height = if relativeY and growsY then 0 else frame.height
			return size(child, reference)
		end
		local first = size(child, frame)
		if relativeX and growsY and not growsX and read(child, "TextWrapped") == true then
			local natural = textBounds(child, frame, first, true, true)
			if natural then
				first.width = natural.X + reader.edges(child, first, true) * first.scale
				first.height = math.max(
					authored.Y.Scale * frame.height + math.max(0, authored.Y.Offset) * frame.scale,
					natural.Y + reader.edges(child, first, false) * first.scale
				)
			end
		end
		return first
	end

	local function calculateSize(object: Instance, parent: Rectangle, widthOverride: number?): Rectangle
		writeBasis { object = object }
		local rect, factor = authoredRectangle(object, parent, widthOverride)
		local autoX, autoY = reader.growth(object)
		if not autoX and not autoY then
			return rect
		end
		autoX = autoX and widthOverride == nil
		local scale = rect.scale
		local scaledPadding = false
		local function paddingOf(properties: { string }): number
			local total = 0
			for _, property in properties do
				local padding = reader.padding(object, property)
				if padding ~= nil then
					local unit = Values.dimension(padding)
					scaledPadding = scaledPadding or unit.Scale ~= 0
					total += unit.Offset
				end
			end
			return total * scale
		end
		local paddingX, paddingY = paddingOf(Reading.PAD_X), paddingOf(Reading.PAD_Y)
		local constraint = childWhichIsA(object, "UISizeConstraint")
		local minimum = if constraint then Values.vector(read(constraint, "MinSize")) else nil
		local maximum = if constraint then Values.vector(read(constraint, "MaxSize")) else nil
		local function around(width: number, height: number): (number, number)
			local outerWidth, outerHeight = width + paddingX, height + paddingY
			if maximum then
				outerWidth = math.max(width, math.min(outerWidth, maximum.X * scale))
				outerHeight = math.max(height, math.min(outerHeight, maximum.Y * scale))
			end
			return outerWidth, outerHeight
		end
		local function stretch(target: Rectangle, width: number, height: number): Rectangle
			target.width = if autoX then math.max(target.width, width) else target.width
			target.height = if autoY then math.max(target.height, height) else target.height
			return target
		end
		local function limited(frame: Rectangle): Rectangle
			local result = table.clone(frame)
			if minimum and maximum then
				result.width = math.clamp(frame.width, minimum.X * scale, math.max(minimum.X, maximum.X) * scale)
				result.height = math.clamp(frame.height, minimum.Y * scale, math.max(minimum.Y, maximum.Y) * scale)
			end
			return result
		end
		local content = reader.content(object, parent, rect)
		local grid = childWhichIsA(object, "UIGridLayout")
		if grid then
			refuseIf(scaledPadding, object, "AutomaticSize with scaled padding around a grid")
			local cell = Values.dimensions(read(grid, "CellSize"))
			if (autoX and cell.X.Scale ~= 0) or (autoY and cell.Y.Scale ~= 0) then
				unsupported(grid, "grid cells relative to an automatic parent axis")
			end
			local measured = Grid.measure(grid, content, read)
			return stretch(rect, around(measured.width, measured.height))
		end
		local list = childWhichIsA(object, "UIListLayout")
		local horizontal = list ~= nil and enum(list, "FillDirection", "Vertical") == "Horizontal"
		local wraps = list ~= nil and read(list, "Wraps") == true
		local children = reader.shown(object)
		local relativeX: Instance?, relativeY: Instance? = nil, nil
		for _, child in children do
			local own = Values.dimensions(read(child, "Size"))
			local pos, anchor = Values.dimensions(read(child, "Position")), Values.vector(read(child, "AnchorPoint"))
			if autoX and (own.X.Scale ~= 0 or (list == nil and (pos.X.Scale ~= 0 or anchor.X ~= 0))) then
				relativeX = child
			end
			if autoY and (own.Y.Scale ~= 0 or (list == nil and (pos.Y.Scale ~= 0 or anchor.Y ~= 0))) then
				relativeY = child
			end
		end
		local function grow(width: number, height: number): Rectangle
			if relativeX and Float.f32(width) > Float.f32(rect.width) then
				unsupported(relativeX, "size relative to a growing automatic parent X axis")
			end
			if relativeY and Float.f32(height) > Float.f32(rect.height) then
				unsupported(relativeY, "size relative to a growing automatic parent Y axis")
			end
			return stretch(rect, if relativeX then rect.width else width, if relativeY then rect.height else height)
		end
		if list and wraps and not (if horizontal then autoX else autoY) then
			local measured = measureList(list, content)
			return grow(around(measured.width, measured.height))
		elseif list and not wraps and (relativeX or relativeY) then
			local projected = table.clone(rect)
			if relativeX then
				projected.width = math.max(rect.width, parent.width * factor)
			end
			if relativeY then
				projected.height = math.max(rect.height, parent.height * factor)
			end
			local first = measureList(list, reader.content(object, parent, limited(projected)), function(child, frame)
				return firstSize(child, frame, not horizontal, horizontal)
			end)
			stretch(rect, around(first.width, first.height))
			local reference = limited(rect)
			local second = measureList(list, reader.content(object, parent, reference))
			stretch(rect, around(second.width, second.height))
			if rect.width ~= reference.width or rect.height ~= reference.height then
				writeBasis { object = object, value = { width = reference.width, height = reference.height } }
			end
			return rect
		end
		local gap = 0
		if list then
			local unit = Values.dimension(read(list, "Padding"))
			refuseIf(unit.Scale ~= 0, object, "AutomaticSize with scaled list padding")
			gap = unit.Offset * scale
		end
		local bounds = textBounds(object, parent, rect, true, if widthOverride ~= nil then false else nil)
		local width, height = 0, 0
		if bounds then
			width = bounds.intrinsicX
			height = if widthOverride ~= nil and autoY then bounds.intrinsicY else bounds.Y
		end
		if list then
			for _, child in children do
				local own = size(child, content)
				width = if horizontal then width + own.width else math.max(width, own.width)
				height = if horizontal then math.max(height, own.height) else height + own.height
			end
			local gaps = math.max(0, #children - 1) * gap
			if not horizontal then
				height += gaps
			else
				width += gaps
				if autoY and not autoX and not wraps then
					height = measureList(list, content).height
				end
			end
		elseif relativeX or relativeY then
			stretch(rect, width + paddingX, height + paddingY)
			local authored = Values.dimensions(read(object, "Size"))
			local offsets = table.clone(rect)
			offsets.width = if autoX then math.max(0, authored.X.Offset) * scale else rect.width
			offsets.height = if autoY then math.max(0, authored.Y.Offset) * scale else rect.height
			local frame = limited(offsets)
			frame.roomWidth, frame.roomHeight = content.roomWidth, content.roomHeight
			stretch(
				rect,
				around(reader.reach(children, frame, function(child)
					return firstSize(child, frame, true, true)
				end))
			)
			local reference = limited(rect)
			local inner = reader.content(object, parent, reference)
			inner.roomWidth, inner.roomHeight = content.roomWidth, content.roomHeight
			stretch(
				rect,
				around(reader.reach(children, inner, function(child)
					return size(child, inner)
				end))
			)
			writeBasis { object = object, value = { width = reference.width, height = reference.height } }
			return rect
		else
			local farX, farY = reader.reach(children, content, function(child)
				return size(child, content)
			end)
			width = math.max(width, farX)
			height = math.max(height, farY)
		end
		if bounds and #children == 0 then
			local limit = maximum or { X = math.huge, Y = math.huge }
			local wide = naturalExtent(width, paddingX, scale, limit.X)
			local tall = naturalExtent(height, paddingY, scale, limit.Y)
			rect.naturalWidth, rect.naturalHeight = wide, tall
			grow(Float.f32(wide * Float.f32(scale)), Float.f32(tall * Float.f32(scale)))
		else
			grow(around(width, height))
		end
		if autoY and widthOverride ~= nil and isText(object) and maximum then
			rect.height = math.min(rect.height, maximum.Y * scale)
		end
		return rect
	end

	local function keptEntries(object: Instance): { Known }
		local stamp, epoch = environment.layoutStamp(object), environment.layoutEpoch()
		local kept: Kept? = keptSizes[object]
		if kept and kept.stamp == stamp and kept.epoch == epoch then
			return kept.entries
		end
		local entries: { Known } = {}
		keptSizes[object] = { stamp = stamp, epoch = epoch, entries = entries }
		return entries
	end

	size = function(object: Instance, parent: Rectangle, widthOverride: number?): Rectangle
		local cache = measurements
		local entries: { Known } = if cache then cache[object] or {} else {}
		local known = recall(entries, parent, widthOverride)
		if known == nil then
			local kept = keptEntries(object)
			known = recall(kept, parent, widthOverride)
			local first, asked = #basisWrites + 1, table.clone(parent)
			local value = if known then nil else calculateSize(object, parent, widthOverride)
			if value and cache then
				local writes = table.move(basisWrites, first, #basisWrites, 1, {})
				known = { parent = asked, override = widthOverride, value = table.clone(value), writes = writes }
				table.insert(kept, assert(known))
			end
			if cache then
				table.insert(entries, assert(known))
				cache[object] = entries
			end
			if value then
				return value
			end
		end
		local found = assert(known)
		for _, write in found.writes do
			writeBasis(write)
		end
		return table.clone(found.value)
	end

	return {
		size = measuredSize,
		list = measureList,
		basisOf = function(object: Instance): Basis?
			return bases[object]
		end,
		remembering = function(body: () -> ())
			measurements = {}
			local ok, failure = pcall(body)
			measurements = nil
			table.clear(basisWrites)
			if not ok then
				error(failure, 0)
			end
		end,
	}
end

return { create = create }
