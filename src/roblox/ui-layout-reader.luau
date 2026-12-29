--!strict

local Environment = require "./environment"
local Enum = require "./datatypes/enum"
local List = require "./ui-list-layout"
local Float = require "./datatypes/float"
local Values = require "./ui-values"
local Projection = require "./ui-projection"

export type Instance = Environment.Instance
export type Vector = { X: number, Y: number }
export type Rectangle = List.Rectangle
export type Options = {
	manualFrames: boolean?,
	roots: () -> { Instance },
	viewport: () -> Vector,
	origin: (() -> Vector)?,
	screenArea: ((Instance) -> { x: number, y: number, width: number, height: number })?,
	projection: Projection.Host?,
	ignoreDecorativeWorldGui: boolean?,
	read: ((Instance, string) -> unknown)?,
	component: ((Instance, string, string) -> unknown)?,
	vector: ((number, number) -> unknown)?,
	measureBounds: Values.Measure?,
	measureLineHeight: Values.MeasureLineHeight?,
	truncateBounds: Values.Truncate?,
}
export type Reader = {
	read read: (Instance, string) -> unknown,
	read enum: (Instance, string, string) -> string,
	read num: (Instance, string, number) -> number,
	read growth: (Instance) -> (boolean, boolean),
	read textGrowth: (Instance) -> (boolean, boolean),
	read padding: (Instance, string) -> unknown,
	read maximum: (Instance) -> Vector?,
	read inset: (Instance, Rectangle) -> Rectangle,
	read edges: (Instance, Rectangle, alongX: boolean) -> number,
	read within: (Instance, Rectangle, extent: number, alongX: boolean) -> number,
	read room: (Instance, parent: Rectangle, Rectangle, alongX: boolean) -> number,
	read content: (Instance, parent: Rectangle, Rectangle) -> Rectangle,
	read shown: (Instance) -> { Instance },
	read reach: ({ Instance }, Rectangle, (Instance) -> Rectangle) -> (number, number),
}

local PAD_X, PAD_Y = { "PaddingLeft", "PaddingRight" }, { "PaddingTop", "PaddingBottom" }

local function refusalOf(failure: unknown): string
	if type(failure) == "string" and string.find(failure, "unsupported_", 1, true) then
		return failure
	end
	error(failure, 0)
end

local function unsupported(object: Instance, mechanism: string): never
	error("unsupported_ui_layout: " .. object:GetFullName() .. " requires " .. mechanism, 0)
end

local function refuseIf(condition: boolean, object: Instance, mechanism: string)
	if condition then
		unsupported(object, mechanism)
	end
end

local function isText(object: Instance): boolean
	return object:IsA "TextLabel" or object:IsA "TextButton" or object:IsA "TextBox"
end

local function dimension(unit: Values.Dimension, extent: number, scale: number): number
	return unit.Scale * extent + unit.Offset * scale
end

local function padded(
	start: number,
	extent: number,
	leading: number,
	trailing: number,
	grows: boolean
): (number, number)
	local origin = start + math.min(0, extent) + leading
	local room = math.abs(extent) - leading - trailing
	if room < 0 and not grows then
		return origin + room, -room
	end
	return origin, math.max(0, room)
end

local function create(environment: Environment.Environment, options: Options): Reader
	local originalRead: (Instance, string) -> unknown = options.read or environment.propertyOf
	local function interactive(object: Instance): boolean
		if object:IsA "GuiObject" then
			if originalRead(object, "Visible") == false then
				return false
			end
			if
				object:IsA "GuiButton"
				or originalRead(object, "Active") == true
				or originalRead(object, "Selectable") == true
			then
				return true
			end
		elseif object:IsA "UIDragDetector" and originalRead(object, "Enabled") ~= false then
			return true
		end
		for _, child in object:GetChildren() do
			if interactive(child) then
				return true
			end
		end
		return false
	end
	local function read(object: Instance, property: string): unknown
		if
			property == "Enabled"
			and options.ignoreDecorativeWorldGui == true
			and object:IsA "LayerCollector"
			and not object:IsA "ScreenGui"
			and not interactive(object)
		then
			return false
		end
		return originalRead(object, property)
	end
	local function enum(object: Instance, property: string, fallback: string): string
		local value = read(object, property)
		local item = Enum.itemValue(value)
		return if item
			then item.Name
			elseif value == nil then fallback
			else tostring(value):match "([^%.]+)$" or fallback
	end
	local function num(object: Instance, property: string, fallback: number): number
		local value = read(object, property)
		return if type(value) == "number" then value else fallback
	end
	local function growth(object: Instance): (boolean, boolean)
		local automatic = if object:IsA "GuiObject" then enum(object, "AutomaticSize", "None") else "None"
		return automatic == "X" or automatic == "XY", automatic == "Y" or automatic == "XY"
	end
	local function textGrowth(object: Instance): (boolean, boolean)
		local parent = object.Parent
		if parent and parent:FindFirstChildWhichIsA "UIGridLayout" then
			return false, false
		end
		return growth(object)
	end
	local function paddingValue(object: Instance, property: string): unknown
		if options.component then
			return options.component(object, "UIPadding", property)
		end
		local padding = object:FindFirstChildWhichIsA "UIPadding"
		return if padding then read(padding, property) else nil
	end
	local function maximum(object: Instance): Vector?
		local constraint = object:FindFirstChildWhichIsA "UISizeConstraint"
		return if constraint then Values.vector(read(constraint, "MaxSize")) else nil
	end

	local function inset(object: Instance, rect: Rectangle): Rectangle
		if not object:IsA "GuiObject" and not object:IsA "LayerCollector" then
			return rect
		end
		local padding = paddingValue(object, "PaddingLeft")
		if padding == nil and rect.width >= 0 and rect.height >= 0 then
			return rect
		end
		local function pad(property: string, extent: number): number
			return if padding == nil
				then 0
				else dimension(Values.dimension(paddingValue(object, property)), extent, rect.scale)
		end
		local growsX, growsY = growth(object)
		local scrolling = object:IsA "ScrollingFrame"
		local x, width =
			padded(rect.x, rect.width, pad("PaddingLeft", rect.width), pad("PaddingRight", rect.width), growsX)
		local y, height =
			padded(rect.y, rect.height, pad("PaddingTop", rect.height), pad("PaddingBottom", rect.height), growsY)
		return {
			x = x,
			y = y,
			width = width,
			height = height,
			scale = rect.scale,
			flexWidth = if scrolling and growsX then rect.width else nil,
			flexHeight = if scrolling and growsY then rect.height else nil,
		}
	end
	local function edges(object: Instance, rect: Rectangle, alongX: boolean): number
		local total, extent = 0, if alongX then rect.width else rect.height
		for _, property in if alongX then PAD_X else PAD_Y do
			local padding = paddingValue(object, property)
			if padding ~= nil then
				local unit = Values.dimension(padding)
				total += unit.Scale * extent / rect.scale + unit.Offset
			end
		end
		return total
	end
	local function within(object: Instance, rect: Rectangle, extent: number, alongX: boolean): number
		local factor = Float.f32(rect.scale)
		if factor == 0 then
			return 0
		end
		local recorded = if alongX then rect.naturalWidth else rect.naturalHeight
		local natural = if recorded ~= nil and Float.f32(recorded * factor) == Float.f32(extent)
			then recorded
			else Float.f32(extent / factor)
		return math.max(0, Float.f32(Float.f32(natural - edges(object, rect, alongX)) * factor))
	end
	local function room(object: Instance, parent: Rectangle, rect: Rectangle, alongX: boolean): number
		local pos, anchors = Values.dimensions(read(object, "Position")), Values.vector(read(object, "AnchorPoint"))
		local across = if alongX then parent.roomWidth or parent.width else parent.roomHeight or parent.height
		local start = dimension(if alongX then pos.X else pos.Y, across, parent.scale)
		local anchor = if alongX then anchors.X else anchors.Y
		local available = (1 - anchor) * (across - start) + anchor * start
		local limit = maximum(object)
		if limit then
			available = math.min(available, (if alongX then limit.X else limit.Y) * rect.scale)
		end
		return within(object, rect, available, alongX)
	end
	local function content(object: Instance, parent: Rectangle, frame: Rectangle): Rectangle
		local growsX, growsY = growth(object)
		local inner = inset(object, frame)
		if not growsX and not growsY then
			return inner
		end
		inner = table.clone(inner)
		if growsX then
			inner.roomWidth = room(object, parent, frame, true)
		end
		if growsY then
			inner.roomHeight = room(object, parent, frame, false)
		end
		return inner
	end
	local function shown(object: Instance): { Instance }
		local children: { Instance } = {}
		for _, child in object:GetChildren() do
			if child:IsA "GuiObject" and read(child, "Visible") ~= false then
				table.insert(children, child)
			end
		end
		return children
	end
	local function reach(children: { Instance }, frame: Rectangle, sizeOf: (Instance) -> Rectangle): (number, number)
		local farX, farY = 0, 0
		for _, child in children do
			local own = sizeOf(child)
			local pos, anchor = Values.dimensions(read(child, "Position")), Values.vector(read(child, "AnchorPoint"))
			farX = math.max(farX, dimension(pos.X, frame.width, frame.scale) + (1 - anchor.X) * own.width)
			farY = math.max(farY, dimension(pos.Y, frame.height, frame.scale) + (1 - anchor.Y) * own.height)
		end
		return farX, farY
	end
	return {
		read = read,
		enum = enum,
		num = num,
		growth = growth,
		textGrowth = textGrowth,
		padding = paddingValue,
		maximum = maximum,
		inset = inset,
		edges = edges,
		within = within,
		room = room,
		content = content,
		shown = shown,
		reach = reach,
	}
end

return {
	create = create,
	dimension = dimension,
	isText = isText,
	refusalOf = refusalOf,
	refuseIf = refuseIf,
	unsupported = unsupported,
	PAD_X = PAD_X,
	PAD_Y = PAD_Y,
}
