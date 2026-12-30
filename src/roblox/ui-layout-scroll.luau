--!strict

local Environment = require "./environment"
local Grid = require "./ui-grid-layout"
local Values = require "./ui-values"
local Reading = require "./ui-layout-reader"
local Size = require "./ui-layout-size"

type Instance = Reading.Instance
type Rectangle = Reading.Rectangle
type Vector = Reading.Vector
type Geometry = { [string]: Vector }
export type Canvas = { content: Rectangle, window: Vector, canvas: Vector, position: Vector }
export type Scrolling = {
	read canvas: (Instance, Rectangle, parent: Rectangle) -> Canvas,
	read validate: (Instance, Rectangle, Canvas) -> (),
	read remember: (Instance) -> (),
	read forget: (Instance) -> (),
}

local PROPERTIES = { "AbsoluteSize", "AbsoluteWindowSize", "AbsoluteCanvasSize" }
local ZERO: Vector = { X = 0, Y = 0 }

local function create(environment: Environment.Environment, reader: Reading.Reader, sizing: Size.Sizing): Scrolling
	local read, enum, num = reader.read, reader.enum, reader.num
	local childWhichIsA = environment.childWhichIsA
	local published = Values.weak<<Instance, Geometry>>()

	local function boundsOf(object: Instance): Geometry
		local bounds: Geometry = {}
		for _, property in PROPERTIES do
			local ok, value = pcall(environment.propertyOf, object, property)
			bounds[property] = if value == nil or not ok then ZERO else Values.vector(value)
		end
		return bounds
	end

	local function automaticExtent(object: Instance, width: number, height: number, scale: number): (number, number)
		local inner = reader.inset(object, { x = 0, y = 0, width = width, height = height, scale = scale })
		local padX, padY = width - inner.width, height - inner.height
		local grid = childWhichIsA(object, "UIGridLayout")
		local list = childWhichIsA(object, "UIListLayout")
		if grid or list then
			local measured = if grid then Grid.measure(grid, inner, read) else sizing.list(assert(list), inner)
			return measured.width + padX, measured.height + padY
		end
		local farX, farY = reader.reach(reader.shown(object), inner, function(child)
			return sizing.size(child, inner)
		end)
		return farX + padX, farY + padY
	end

	local function canvasOf(object: Instance, rect: Rectangle, parent: Rectangle): Canvas
		local scale = rect.scale
		local thickness = (num(object, "ScrollBarThickness", 12) + num(object, "BorderSizePixel", 1)) * scale
		local direction = enum(object, "ScrollingDirection", "XY")
		local alongX, alongY = direction ~= "Y", direction ~= "X"
		local authored = Values.dimensions(read(object, "CanvasSize"))
		local parentScale = math.max(parent.scale, 0.000001)
		local authoredX = Reading.dimension(authored.X, parent.width, parent.scale) * scale / parentScale
		local authoredY = Reading.dimension(authored.Y, parent.height, parent.scale) * scale / parentScale
		local automatic = enum(object, "AutomaticCanvasSize", "None")
		local autoX, autoY = automatic == "X" or automatic == "XY", automatic == "Y" or automatic == "XY"
		local insetX = enum(object, "VerticalScrollBarInset", "None")
		local insetY = enum(object, "HorizontalScrollBarInset", "None")
		local showX, showY = false, false
		local function reserve(mode: string, shown: boolean): number
			return if mode == "Always" or (mode == "ScrollBar" and shown) then thickness else 0
		end
		local function view(): (number, number)
			return rect.width - reserve(insetX, showY), rect.height - reserve(insetY, showX)
		end
		local canvasX, canvasY = 0, 0
		for _ = 1, 3 do
			local viewX, viewY = view()
			canvasX = math.max(authoredX, viewX)
			canvasY = math.max(authoredY, viewY)
			if autoX or autoY then
				local contentX, contentY = automaticExtent(object, canvasX, canvasY, scale)
				canvasX = if autoX then math.max(canvasX, contentX) else canvasX
				canvasY = if autoY then math.max(canvasY, contentY) else canvasY
			end
			local nextX, nextY = alongX and canvasX > viewX, alongY and canvasY > viewY
			if nextX == showX and nextY == showY then
				break
			end
			showX, showY = nextX, nextY
		end
		local viewX, viewY = view()
		local requested = Values.vector(read(object, "CanvasPosition"))
		local position = {
			X = math.clamp(requested.X, 0, math.max(0, canvasX - viewX)),
			Y = math.clamp(requested.Y, 0, math.max(0, canvasY - viewY)),
		}
		return {
			content = reader.inset(object, {
				x = rect.x - position.X,
				y = rect.y - position.Y,
				width = canvasX,
				height = canvasY,
				scale = scale,
			}),
			window = {
				X = rect.width - (if showY then thickness else 0),
				Y = rect.height - (if showX then thickness else 0),
			},
			canvas = { X = canvasX, Y = canvasY },
			position = position,
		}
	end

	local function validate(object: Instance, rect: Rectangle, scrolled: Canvas)
		local requested, pos = Values.vector(read(object, "CanvasPosition")), scrolled.position
		if pos.X == requested.X and pos.Y == requested.Y then
			return
		end
		local supplied, previous = boundsOf(object), published[object]
		local computed = {
			AbsoluteSize = { X = rect.width, Y = rect.height },
			AbsoluteWindowSize = scrolled.window,
			AbsoluteCanvasSize = scrolled.canvas,
		}
		local stale: { string }, details: { string } = {}, {}
		for _, property in PROPERTIES do
			local value, prev = supplied[property], if previous then previous[property] else ZERO
			if value.X ~= prev.X or value.Y ~= prev.Y then
				table.insert(stale, property)
			end
			local nextVal = computed[property]
			table.insert(details, `{property}=({value.X}, {value.Y}), computed=({nextVal.X}, {nextVal.Y})`)
		end
		if #stale > 0 then
			Reading.unsupported(
				object,
				"layout-owned scrolling geometry before clamping CanvasPosition; stale/poked "
					.. table.concat(stale, ", ")
					.. "; "
					.. table.concat(details, "; ")
					.. `; CanvasPosition=({requested.X}, {requested.Y}), computed=({pos.X}, {pos.Y}); author Size and CanvasSize or exclude the poked frame from layout roots`
			)
		end
	end

	return {
		canvas = canvasOf,
		validate = validate,
		remember = function(object: Instance)
			published[object] = boundsOf(object)
		end,
		forget = function(object: Instance)
			published[object] = nil
		end,
	}
end

return { create = create }
