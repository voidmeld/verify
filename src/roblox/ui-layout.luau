--!strict

local Environment = require "./environment"
local Enum = require "./datatypes/enum"
local Datatypes = require "./datatypes"
local Grid = require "./ui-grid-layout"
local List = require "./ui-list-layout"
local Float = require "./datatypes/float"
local Values = require "./ui-values"
local SelectionScroll = require "./ui-selection-scroll"
local Projection = require "./ui-projection"

type Instance = Environment.Instance
type Vector = { X: number, Y: number }
type TextMeasurement = { X: number, Y: number, intrinsicX: number, intrinsicY: number, fits: boolean }
type Rectangle = List.Rectangle
type Turn = { x: number, y: number, angle: number }
export type ProjectionHost = Projection.Host
type Measure = (Values.TextParameters, number?) -> (unknown, ...Values.TextShape)
export type Options = {
	roots: () -> { Instance },
	viewport: () -> Vector,
	origin: (() -> Vector)?,
	screenArea: ((Instance) -> { x: number, y: number, width: number, height: number })?,
	projection: Projection.Host?,
	ignoreDecorativeWorldGui: boolean?,
	read: ((Instance, string) -> unknown)?,
	component: ((Instance, string, string) -> unknown)?,
	vector: ((number, number) -> unknown)?,
	measureBounds: Measure?,
	measureLineHeight: ((Values.TextParameters, number, number) -> number)?,
	truncateBounds: ((Values.TextParameters, string, number, boolean) -> (number?, ...number?))?,
}
export type Controller = {
	step: () -> (),
	flush: (Instance) -> (),
	busy: (() -> boolean)?,
	objectsAtPosition: (root: Instance, x: number, y: number, candidates: { Instance }?) -> { Instance },
	close: () -> (),
}

local MEASURED: { [string]: { string } } = {
	GuiBase2d = { "AbsolutePosition", "AbsoluteSize", "AbsoluteRotation" },
	UIGridStyleLayout = { "AbsoluteContentSize" },
	UIGridLayout = { "AbsoluteCellSize", "AbsoluteCellCount" },
	ScrollingFrame = { "AbsoluteCanvasSize", "AbsoluteWindowSize" },
	TextLabel = { "TextBounds", "TextFits" },
	TextButton = { "TextBounds", "TextFits" },
	TextBox = { "TextBounds", "TextFits" },
}
local TEXTS = { "TextLabel", "TextButton", "TextBox" }
local SCROLL_CLASSES = { "ScrollingFrame" }
local SCROLL_PROPS = { "AbsoluteSize", "AbsoluteWindowSize", "AbsoluteCanvasSize" }
local PAD_X, PAD_Y = { "PaddingLeft", "PaddingRight" }, { "PaddingTop", "PaddingBottom" }
local PAD_ALL = { "PaddingLeft", "PaddingRight", "PaddingTop", "PaddingBottom" }
local ZERO_VEC: Vector = { X = 0, Y = 0 }
local WEAK_KEYS = { __mode = "ks" }
local EVERY: { string } = {}
for class in MEASURED do
	table.insert(EVERY, class)
end
local TALLEST, NO_ROOM, PASSES_PER_STEP = 100, -1, 64
local BROKEN_ROOM = "RichText with TextWrapped in a width that is not a whole number of pixels"

local function refusalOf(failure: unknown): string
	if type(failure) == "string" and string.find(failure, "unsupported_", 1, true) then
		return failure
	end
	error(failure, 0)
end

local function isText(object: Instance): boolean
	return object:IsA "TextLabel" or object:IsA "TextButton" or object:IsA "TextBox"
end

local function box(w: number, h: number, s: number, x: number?, y: number?): Rectangle
	return { x = x or 0, y = y or 0, width = w, height = h, scale = s }
end

local function unsupported(object: Instance, mechanism: string): never
	error("unsupported_ui_layout: " .. object:GetFullName() .. " requires " .. mechanism, 0)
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

local function rotate(x: number, y: number, turn: Turn, sign: number): (number, number)
	local radians = math.rad(turn.angle) * sign
	local c, s = math.cos(radians), math.sin(radians)
	local dx, dy = x - turn.x, y - turn.y
	return turn.x + dx * c - dy * s, turn.y + dx * s + dy * c
end

local function clippedHeight(heightOf: (number) -> number, lines: number, room: number): number
	while lines > 1 and math.floor(heightOf(lines)) > room do
		lines -= 1
	end
	return math.floor(heightOf(lines))
end

local function naturalExtent(extent: number, padding: number, scale: number): number
	local factor = Float.f32(scale)
	return if factor == 0 then 0 else Float.f32(Float.f32(extent / factor) + Float.f32(padding / scale))
end

local function attach(environment: Environment.Environment, options: Options): Controller
	local originalRead: (Instance, string) -> unknown = options.read or environment.propertyOf
	local vector: (number, number) -> unknown = options.vector or Datatypes.Vector2.new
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
	local function dimension(unit: Values.Dimension, extent: number, scale: number): number
		return unit.Scale * extent + unit.Offset * scale
	end
	local function lineHeightFn(params: Values.TextParameters, strut: number, spacing: number): (number) -> number
		local step = Float.f32(Float.f32(spacing) * strut)
		return function(count: number): number
			return if options.measureLineHeight
				then options.measureLineHeight(params, count, spacing)
				else Float.f32(strut + step * (count - 1))
		end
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
	local function paddingValue(object: Instance, property: string): unknown
		if options.component then
			return options.component(object, "UIPadding", property)
		end
		local padding = object:FindFirstChildWhichIsA "UIPadding"
		return if padding then read(padding, property) else nil
	end
	local function growthOf(object: Instance): string
		local parent = object.Parent
		return if parent and parent:FindFirstChildWhichIsA "UIGridLayout"
			then "None"
			else enum(object, "AutomaticSize", "None")
	end
	local function textSizeRange(constraint: Instance): (number, number)
		local lo = math.clamp(math.floor(num(constraint, "MinTextSize", 1)), 1, 100)
		return lo, math.clamp(math.floor(num(constraint, "MaxTextSize", 100)), lo, 100)
	end
	local function shownText(object: Instance): (string, boolean)
		local text = Values.string(read(object, "Text"))
		if text == "" and object:IsA "TextBox" then
			return Values.string(read(object, "PlaceholderText")), false
		end
		return text, read(object, "RichText") == true
	end

	local projected: { [Instance]: Projection.Area | false } = {}
	local validated: { [Instance]: { stamp: number, epoch: number, automatic: string, projected: boolean, projection: number? } } =
		{}
	setmetatable(projected, WEAK_KEYS)
	setmetatable(validated, WEAK_KEYS)
	local validationProjection: number? = nil
	local function validate(object: Instance, automatic: string)
		local stamp, epoch = environment.layoutStamp(object), environment.layoutEpoch()
		local prev = validated[object]
		if
			prev
			and prev.stamp == stamp
			and prev.epoch == epoch
			and prev.automatic == automatic
			and (not prev.projected or prev.projection == validationProjection)
		then
			return
		end
		if object:IsA "BillboardGui" then
			projected[object] = Projection.resolve(object, read, options.projection) or false
		elseif object:IsA "LayerCollector" and not object:IsA "ScreenGui" then
			unsupported(object, object.ClassName)
		end
		local isGui = object:IsA "GuiObject"
		local childAutomatic = if isGui then enum(object, "AutomaticSize", "None") else "None"
		if isGui then
			num(object, "Rotation", 0)
			local parent = object.Parent
			if
				enum(object, "SizeConstraint", "RelativeXY") ~= "RelativeXY"
				and parent ~= nil
				and parent:IsA "GuiObject"
				and automatic ~= "None"
			then
				local authored = Values.dimensions(read(object, "Size"))
				if authored.X.Scale ~= 0 or authored.Y.Scale ~= 0 then
					unsupported(object, "SizeConstraint under automatic size")
				end
			end
			if childAutomatic ~= "None" and isText(object) and options.measureBounds == nil then
				unsupported(object, "AutomaticSize text measurement")
			end
		end
		if object:IsA "StyleLink" and options.read == nil then
			unsupported(object, "StyleLink without a styled property reader")
		end
		if object:IsA "UITableLayout" or object:IsA "UIPageLayout" then
			unsupported(object, object.ClassName)
		end
		if object:IsA "UIAspectRatioConstraint" then
			local ratio = num(object, "AspectRatio", 1)
			if ratio <= 0 or ratio >= math.huge or ratio ~= ratio then
				unsupported(object, "invalid aspect ratio")
			end
			local parent = object.Parent
			if parent and parent:IsA "GuiObject" and enum(parent, "AutomaticSize", "None") ~= "None" then
				unsupported(parent, "aspect constraint with automatic size")
			end
		end
		local hasProjection = object:IsA "BillboardGui"
		for _, child in object:GetChildren() do
			validate(child, childAutomatic)
			hasProjection = hasProjection or validated[child].projected
		end
		validated[object] = {
			stamp = stamp,
			epoch = epoch,
			automatic = automatic,
			projected = hasProjection,
			projection = validationProjection,
		}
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
		local automatic = if object:IsA "GuiObject" then enum(object, "AutomaticSize", "None") else "None"
		local growsX, growsY = automatic == "X" or automatic == "XY", automatic == "Y" or automatic == "XY"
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
	local function growthRoom(object: Instance, parent: Rectangle, scale: number, alongX: boolean): number
		local pos, anchors = Values.dimensions(read(object, "Position")), Values.vector(read(object, "AnchorPoint"))
		local across = if alongX then parent.roomWidth or parent.width else parent.roomHeight or parent.height
		local start = dimension(if alongX then pos.X else pos.Y, across, parent.scale)
		local anchor = if alongX then anchors.X else anchors.Y
		local room = (1 - anchor) * (across - start) + anchor * start
		local constraint = object:FindFirstChildWhichIsA "UISizeConstraint"
		if constraint then
			local maximum = Values.vector(read(constraint, "MaxSize"))
			room = math.min(room, (if alongX then maximum.X else maximum.Y) * scale)
		end
		return room
	end
	local function contentOf(object: Instance, parent: Rectangle, frame: Rectangle): Rectangle
		local automatic = if object:IsA "GuiObject" then enum(object, "AutomaticSize", "None") else "None"
		local content = inset(object, frame)
		if automatic == "None" then
			return content
		end
		content = table.clone(content)
		if automatic ~= "Y" then
			content.roomWidth = within(object, frame, growthRoom(object, parent, frame.scale, true), true)
		end
		if automatic ~= "X" then
			content.roomHeight = within(object, frame, growthRoom(object, parent, frame.scale, false), false)
		end
		return content
	end
	local function wordsFit(measure: Measure, text: string, font: Values.Font, size: number, width: number): boolean
		for word in text:gmatch "[^ \n]+" do
			if Values.vector((measure { Text = word, Font = font, Size = size, Width = 0, Gui = true })).X > width then
				return false
			end
		end
		return true
	end

	local function scaledBounds(
		object: Instance,
		parent: Rectangle,
		rect: Rectangle,
		intrinsic: boolean?,
		growsX: boolean?
	): TextMeasurement
		local measure = assert(options.measureBounds)
		local automatic = growthOf(object)
		local autoX = if growsX ~= nil then growsX else automatic == "X" or automatic == "XY"
		local autoY = automatic == "Y" or automatic == "XY"
		local text, rich = shownText(object)
		if rich and (autoX or autoY) then
			unsupported(object, "TextScaled with RichText and AutomaticSize")
		end
		local contentWidth = within(object, rect, rect.width, true)
		local contentHeight = within(object, rect, rect.height, false)
		local function room(alongX: boolean, inner: number): number
			local available = within(object, rect, growthRoom(object, parent, rect.scale, alongX), alongX)
			if available <= 0 or available < inner then
				unsupported(object, "TextScaled with AutomaticSize in a parent with less room than its own size")
			end
			return available
		end
		local width = if autoX then room(true, contentWidth) else contentWidth
		local height = if autoY then room(false, contentHeight) else contentHeight
		local limit = object:FindFirstChildWhichIsA "UITextSizeConstraint"
		local smallest, largest = 1, 100
		if limit then
			smallest, largest = textSizeRange(limit)
		end
		local font, spacing = Values.font(read(object, "FontFace")), Float.f32(num(object, "LineHeight", 1))
		local struts: { [number]: number } = {}
		local function strutAt(sz: number): number
			local known = struts[sz]
				or Values.vector((measure { Text = "", Font = font, Size = sz, Width = 0, Gui = true })).Y
			struts[sz] = known
			return known
		end
		while largest > smallest and strutAt(largest) > TALLEST do
			largest -= 1
		end
		type Attempt = { width: number, ink: number, lines: number, whole: boolean, heightOf: (number) -> number }
		local function attempt(sz: number, w: number): Attempt
			local params: Values.TextParameters =
				{ Text = text, Font = font, Size = sz, Width = w, RichText = rich, Gui = true }
			local strut = strutAt(sz)
			local bounds, shape = measure(params)
			local measured = Values.vector(bounds)
			local whole = rich or (if shape then shape.whole else wordsFit(measure, text, font, sz, w))
			return {
				width = measured.X,
				ink = if shape then shape.ink else measured.X,
				lines = math.round(measured.Y / strut),
				whole = whole,
				heightOf = lineHeightFn(params, strut, spacing),
			}
		end
		local function fits(sz: number, w: number): boolean
			local tried = attempt(sz, w)
			return tried.whole and tried.ink <= w and tried.heightOf(tried.lines) <= height
		end
		local low, high, chosen: number? = smallest, largest, nil
		while low <= high do
			local mid = (low + high) // 2
			if fits(mid, width) then
				chosen, low = mid, mid + 1
			else
				high = mid - 1
			end
		end
		if chosen == 2 and smallest < 2 and largest > 2 and not rich then
			chosen = 1
		elseif rich and chosen ~= nil and strutAt(chosen) == TALLEST then
			unsupported(object, "TextScaled with RichText that still fits at size 100")
		elseif chosen == nil and enum(object, "TextTruncate", "None") ~= "None" then
			unsupported(object, "TextScaled with TextTruncate on text that does not fit at its smallest size")
		end
		local result = attempt(chosen or smallest, width)
		local whole = math.ceil(width)
		if rich and whole > width then
			local larger = (chosen or smallest - 1) + 1
			if
				larger <= largest and fits(larger, whole)
				or attempt(chosen or smallest, whole).width ~= result.width
			then
				unsupported(object, BROKEN_ROOM)
			end
		end
		local full = result.heightOf(result.lines)
		if chosen ~= nil and chosen < largest then
			local strut = strutAt(chosen)
			if strutAt(chosen + 1) > strut + 1 and full * (strut + 1) / strut <= height then
				unsupported(object, "TextScaled at a height between two text sizes of its font")
			end
		end
		if not intrinsic and (autoX and result.width > contentWidth or autoY and full > contentHeight) then
			unsupported(object, "TextScaled with AutomaticSize in a size that the layout changed")
		end
		return {
			X = result.width,
			Y = if full > height then clippedHeight(result.heightOf, result.lines, height) else full,
			intrinsicX = result.width,
			intrinsicY = full,
			fits = result.width <= width and full <= height,
		}
	end

	local textBounds: (Instance, Rectangle, Rectangle, boolean?, boolean?) -> TextMeasurement?
	local function measuredText(
		object: Instance,
		parent: Rectangle,
		rect: Rectangle,
		intrinsic: boolean?,
		growsX: boolean?
	): TextMeasurement?
		if options.measureBounds == nil or not isText(object) then
			return nil
		end
		if read(object, "TextScaled") == true and read(object, "TextWrapped") == true then
			return scaledBounds(object, parent, rect, intrinsic, growsX)
		end
		local rendered = math.floor(num(object, "TextSize", 14) * rect.scale)
		local bound = object:FindFirstChildWhichIsA "UITextSizeConstraint"
		if bound then
			local lo, hi = textSizeRange(bound)
			rendered = math.clamp(rendered, lo, hi)
		end
		if rendered < 1 or rendered > 100 then
			unsupported(object, "out-of-range rendered text size")
		end
		local contentWidth = within(object, rect, math.abs(rect.width), true)
		local contentHeight = within(object, rect, math.abs(rect.height), false)
		local automatic = growthOf(object)
		local autoX = if growsX ~= nil then growsX else automatic == "X" or automatic == "XY"
		local autoY = automatic == "Y" or automatic == "XY"
		local constraint = object:FindFirstChildWhichIsA "UISizeConstraint"
		local maximum = if constraint then Values.vector(read(constraint, "MaxSize")) else nil
		local function room(alongX: boolean): number
			if alongX and growsX then
				return within(object, rect, growthRoom(object, parent, rect.scale, true), true)
			end
			return if maximum == nil
				then math.huge
				else within(object, rect, (if alongX then maximum.X else maximum.Y) * rect.scale, alongX)
		end
		local roomX, roomY = if autoX then room(true) else contentWidth, if autoY then room(false) else contentHeight
		local wrapped = read(object, "TextWrapped") == true
		local text, marked = shownText(object)
		local params: Values.TextParameters = {
			Text = text,
			Font = Values.font(read(object, "FontFace")),
			Size = rendered,
			Width = if wrapped then (if contentWidth > 0 then contentWidth else NO_ROOM) else 0,
			RichText = marked,
			Gui = true,
		}
		if intrinsic and autoX and wrapped then
			params.Width = 0
			local mw = math.min(Values.vector(options.measureBounds(params)).X, roomX)
			params.Width = if mw > 0 then mw else NO_ROOM
		end
		local strut = Values.vector(
			options.measureBounds { Text = "", Font = params.Font, Size = rendered, Width = 0, Gui = true }
		)
		local truncation = enum(object, "TextTruncate", "None")
		local truncated = truncation ~= "None" and not intrinsic
		local bounds, shape =
			options.measureBounds(params, if wrapped or truncated then nil elseif autoX then roomX else contentWidth)
		local measured = Values.vector(bounds)
		if marked and math.ceil(params.Width) > params.Width then
			local whole = table.clone(params)
			whole.Width = math.ceil(params.Width)
			local wider = Values.vector(options.measureBounds(whole))
			if wider.X ~= measured.X or wider.Y ~= measured.Y then
				unsupported(object, BROKEN_ROOM)
			end
		end
		local lines, lineHeight = math.round(measured.Y / strut.Y), num(object, "LineHeight", 1)
		local step, height = Float.f32(Float.f32(lineHeight) * strut.Y), lineHeightFn(params, strut.Y, lineHeight)
		local fullHeight = height(lines)
		local availableHeight = if intrinsic and autoY then roomY else contentHeight
		local rich = truncated and params.RichText == true
		local shownX, shownY, kept = measured.X, fullHeight, lines
		local respaced = rich and wrapped and lines > 1 and params.Text:find "  " ~= nil
		while (wrapped or rich) and kept > 0 and 2 * strut.Y + (kept - 2) * step > availableHeight do
			kept -= 1
		end
		local shortened = truncated and (kept < lines or measured.X > contentWidth)
		if shortened or truncated and respaced then
			if truncation == "SplitWord" and object:IsA "TextBox" then
				unsupported(object, "TextTruncate SplitWord in a TextBox on text that does not fit")
			elseif truncation == "SplitWord" and step ~= strut.Y and shape and not shape.whole then
				unsupported(object, "TextTruncate SplitWord with LineHeight on a word wider than the label")
			end
			local shown: number?, count: number? = nil, nil
			if options.truncateBounds then
				shown, count = options.truncateBounds({
					Text = params.Text,
					Font = params.Font,
					Size = params.Size,
					Width = contentWidth,
					RichText = params.RichText,
					Gui = true,
				}, truncation, kept, wrapped)
			end
			if shown == nil then
				unsupported(object, "TextTruncate on text that does not fit")
			end
			shownX = assert(shown)
			shownY = height(math.max(count or kept, 1))
			if wrapped and (count == nil or (count - 1) * step > availableHeight) then
				shownY = clippedHeight(height, count or lines, availableHeight)
			end
		elseif wrapped and not (params.RichText and truncation == "None") and fullHeight > availableHeight then
			shownY = clippedHeight(height, lines, availableHeight)
		end
		local fits = not shortened
			and measured.X <= roomX
			and (not wrapped and not params.RichText and automatic == "None" or fullHeight <= roomY)
		if automatic ~= "None" and not intrinsic then
			fits = assert(textBounds(object, parent, rect, true, growsX)).fits
		end
		return { X = shownX, Y = shownY, intrinsicX = measured.X, intrinsicY = fullHeight, fits = fits }
	end
	textBounds = function(object, parent, rect, intrinsic, growsX)
		local ok, result = pcall(measuredText, object, parent, rect, intrinsic, growsX)
		if ok then
			return result
		end
		local reason, name = refusalOf(result), object:GetFullName()
		error(if string.find(reason, name, 1, true) then reason else `{reason} ({name})`, 0)
	end

	type BasisWrite = { object: Instance, value: { width: number, height: number }? }
	type Question = { parent: Rectangle, override: number? }
	type Measurement = { question: Question, value: Rectangle, first: number, last: number }
	type KeptSize = { question: Question, value: Rectangle, writes: { BasisWrite } }
	local bases: { [Instance]: { width: number, height: number } } = {}
	local keptSizes: { [Instance]: { stamp: number, epoch: number, entries: { KeptSize } } } = {}
	local placedTrees: { [Instance]: { unknown } } = {}
	setmetatable(bases, WEAK_KEYS)
	setmetatable(keptSizes, WEAK_KEYS)
	setmetatable(placedTrees, WEAK_KEYS)
	local measurements: { [Instance]: { Measurement } }? = nil
	local basisWrites: { BasisWrite } = {}
	local function asked(q: Question, parent: Rectangle, override: number?): boolean
		local b = q.parent
		return b.width == parent.width
			and b.height == parent.height
			and b.scale == parent.scale
			and b.roomWidth == parent.roomWidth
			and b.roomHeight == parent.roomHeight
			and q.override == override
	end
	local function setBasis(object: Instance, width: number, height: number)
		local value = { width = width, height = height }
		bases[object] = value
		if measurements then
			table.insert(basisWrites, { object = object, value = value })
		end
	end

	local size: (Instance, Rectangle, number?) -> Rectangle
	local function measuredSize(object: Instance, parent: Rectangle): Rectangle
		return size(object, parent, nil)
	end
	local function reflowSize(object: Instance, parent: Rectangle, width: number): Rectangle
		return size(object, parent, width)
	end
	local function calculateSize(object: Instance, parent: Rectangle, widthOverride: number?): Rectangle
		bases[object] = nil
		if measurements then
			table.insert(basisWrites, { object = object })
		end
		local authored = Values.dimensions(read(object, "Size"))
		local modifier = object:FindFirstChildWhichIsA "UIScale"
		local scale = parent.scale * (if modifier then num(modifier, "Scale", 1) else 1)
		local sizeConstraint = enum(object, "SizeConstraint", "RelativeXY")
		local automatic = enum(object, "AutomaticSize", "None")
		local function authoredExtent(unit: Values.Dimension, across: number, grows: boolean): number
			local extent = dimension(unit, across, parent.scale)
			return if grows then math.max(extent, unit.Scale * across) else extent
		end
		local width = authoredExtent(
			authored.X,
			if sizeConstraint == "RelativeYY" then parent.height else parent.width,
			automatic == "X" or automatic == "XY"
		)
		local height = authoredExtent(
			authored.Y,
			if sizeConstraint == "RelativeXX" then parent.width else parent.height,
			automatic == "Y" or automatic == "XY"
		)
		local constraint = object:FindFirstChildWhichIsA "UISizeConstraint"
		local minSz: Vector? = if constraint then Values.vector(read(constraint, "MinSize")) else nil
		local maxSz: Vector? = if constraint then Values.vector(read(constraint, "MaxSize")) else nil
		if minSz and maxSz then
			width = math.clamp(width, minSz.X * parent.scale, maxSz.X * parent.scale)
			height = math.clamp(height, minSz.Y * parent.scale, maxSz.Y * parent.scale)
		end
		local factor = if parent.scale == 0 then 0 else scale / parent.scale
		local rect = box(if widthOverride ~= nil then widthOverride else width * factor, height * factor, scale)
		local aspect = object:FindFirstChildWhichIsA "UIAspectRatioConstraint"
		if aspect then
			local ratio = num(aspect, "AspectRatio", 1)
			if ratio <= 0 or ratio >= math.huge then
				unsupported(aspect, "invalid aspect ratio")
			end
			if enum(aspect, "AspectType", "FitWithinMaxSize") == "FitWithinMaxSize" then
				if math.abs(rect.width) > math.abs(rect.height) * ratio then
					rect.width = rect.height * ratio
				end
				rect.height = rect.width / ratio
			elseif enum(aspect, "DominantAxis", "Width") == "Width" then
				rect.width = math.min(rect.width, parent.width * factor, parent.height * ratio * factor)
				rect.height = rect.width / ratio
			else
				rect.height = math.min(rect.height, parent.height * factor, parent.width / ratio * factor)
				rect.width = rect.height * ratio
			end
		end
		if automatic == "None" then
			return rect
		end
		local autoX = (automatic == "X" or automatic == "XY") and widthOverride == nil
		local autoY = automatic == "Y" or automatic == "XY"
		local padding = paddingValue(object, "PaddingLeft")
		local paddingX, paddingY, scaledPadding = 0, 0, false
		if padding then
			for _, property in PAD_ALL do
				if Values.dimension(paddingValue(object, property)).Scale ~= 0 then
					scaledPadding = true
				end
			end
			paddingX = (
				Values.dimension(padding).Offset + Values.dimension(paddingValue(object, "PaddingRight")).Offset
			) * scale
			paddingY = (
				Values.dimension(paddingValue(object, "PaddingTop")).Offset
				+ Values.dimension(paddingValue(object, "PaddingBottom")).Offset
			) * scale
		end
		local function around(cw: number, ch: number): (number, number)
			local ow, oh = cw + paddingX, ch + paddingY
			if maxSz then
				ow = math.max(cw, math.min(ow, maxSz.X * scale))
				oh = math.max(ch, math.min(oh, maxSz.Y * scale))
			end
			return ow, oh
		end
		local content = contentOf(object, parent, rect)
		local grid = object:FindFirstChildWhichIsA "UIGridLayout"
		if grid then
			if scaledPadding then
				unsupported(object, "AutomaticSize with scaled padding around a grid")
			end
			local cell = Values.dimensions(read(grid, "CellSize"))
			if (autoX and cell.X.Scale ~= 0) or (autoY and cell.Y.Scale ~= 0) then
				unsupported(grid, "grid cells relative to an automatic parent axis")
			end
			local measured = Grid.measure(grid, content, read)
			local ow, oh = around(measured.width, measured.height)
			rect.width = if autoX then math.max(rect.width, ow) else rect.width
			rect.height = if autoY then math.max(rect.height, oh) else rect.height
			return rect
		end
		local list = object:FindFirstChildWhichIsA "UIListLayout"
		local horizontal = list ~= nil and enum(list, "FillDirection", "Vertical") == "Horizontal"
		local relativeX: Instance?, relativeY: Instance? = nil, nil
		for _, child in object:GetChildren() do
			if child:IsA "GuiObject" and read(child, "Visible") ~= false then
				local cs, pos, anc =
					Values.dimensions(read(child, "Size")),
					Values.dimensions(read(child, "Position")),
					Values.vector(read(child, "AnchorPoint"))
				if autoX and (cs.X.Scale ~= 0 or (list == nil and (pos.X.Scale ~= 0 or anc.X ~= 0))) then
					relativeX = child
				end
				if autoY and (cs.Y.Scale ~= 0 or (list == nil and (pos.Y.Scale ~= 0 or anc.Y ~= 0))) then
					relativeY = child
				end
			end
		end
		local function firstSize(child: Instance, frame: Rectangle, alongX: boolean, alongY: boolean): Rectangle
			local dims, childAuto = Values.dimensions(read(child, "Size")), enum(child, "AutomaticSize", "None")
			local ref = table.clone(frame)
			if alongX and dims.X.Scale ~= 0 and (childAuto == "X" or childAuto == "XY") and not isText(child) then
				ref.width = 0
			end
			if alongY and dims.Y.Scale ~= 0 and (childAuto == "Y" or childAuto == "XY") and not isText(child) then
				ref.height = 0
			end
			if
				alongX
				and dims.X.Scale ~= 0
				and childAuto == "Y"
				and isText(child)
				and read(child, "TextWrapped") == true
			then
				local first = size(child, ref)
				local natural = textBounds(child, ref, first, true, true)
				if natural then
					first.width = natural.X + edges(child, first, true) * first.scale
					first.height = math.max(
						dims.Y.Scale * ref.height + math.max(0, dims.Y.Offset) * ref.scale,
						natural.Y + edges(child, first, false) * first.scale
					)
					return first
				end
			end
			return size(child, ref)
		end
		local function limited(frame: Rectangle): Rectangle
			local result = table.clone(frame)
			if minSz and maxSz then
				result.width = math.clamp(frame.width, minSz.X * scale, math.max(minSz.X, maxSz.X) * scale)
				result.height = math.clamp(frame.height, minSz.Y * scale, math.max(minSz.Y, maxSz.Y) * scale)
			end
			return result
		end
		local function grow(w: number, h: number)
			if list then
				if autoX and relativeX and Float.f32(w) > Float.f32(rect.width) then
					unsupported(relativeX, "size relative to a growing automatic parent X axis")
				end
				if autoY and relativeY and Float.f32(h) > Float.f32(rect.height) then
					unsupported(relativeY, "size relative to a growing automatic parent Y axis")
				end
			end
			rect.width = if autoX and (list == nil or relativeX == nil) then math.max(rect.width, w) else rect.width
			rect.height = if autoY and (list == nil or relativeY == nil) then math.max(rect.height, h) else rect.height
		end
		if list and (relativeX or relativeY) and read(list, "Wraps") ~= true then
			local proj = table.clone(rect)
			proj.width = if autoX and relativeX then math.max(proj.width, parent.width * factor) else proj.width
			proj.height = if autoY and relativeY then math.max(proj.height, parent.height * factor) else proj.height
			local first = List.measure(list, contentOf(object, parent, limited(proj)), read, function(child, frame)
				return firstSize(child, frame, not horizontal, horizontal)
			end, reflowSize)
			local basis = table.clone(rect)
			local fw, fh = around(first.width, first.height)
			basis.width = if autoX then math.max(rect.width, fw) else rect.width
			basis.height = if autoY then math.max(rect.height, fh) else rect.height
			local ref = limited(basis)
			local second =
				List.measure(list, contentOf(object, parent, table.clone(ref)), read, measuredSize, reflowSize)
			local sw, sh = around(second.width, second.height)
			rect.width = if autoX then math.max(basis.width, sw) else rect.width
			rect.height = if autoY then math.max(basis.height, sh) else rect.height
			if rect.width ~= ref.width or rect.height ~= ref.height then
				setBasis(object, ref.width, ref.height)
			end
			return rect
		end
		if list and read(list, "Wraps") == true and not (if horizontal then autoX else autoY) then
			local measured = List.measure(list, content, read, measuredSize, reflowSize)
			grow(around(measured.width, measured.height))
			return rect
		end
		local gap = 0
		if list then
			local unit = Values.dimension(read(list, "Padding"))
			if unit.Scale ~= 0 then
				unsupported(object, "AutomaticSize with scaled list padding")
			end
			gap = unit.Offset * scale
		end
		local bounds = textBounds(object, parent, rect, true, if widthOverride ~= nil then false else nil)
		local intrinsicW = if bounds then bounds.intrinsicX else 0
		local intrinsicH = if bounds
			then (if widthOverride ~= nil and autoY then bounds.intrinsicY else bounds.Y)
			else 0
		local count = 0
		if list == nil and (relativeX or relativeY) then
			local function reach(frame: Rectangle, isPadded: boolean): (number, number)
				local inner = if isPadded then contentOf(object, parent, frame) else table.clone(frame)
				inner.roomWidth, inner.roomHeight = content.roomWidth, content.roomHeight
				local farX, farY = 0, 0
				for _, child in object:GetChildren() do
					if child:IsA "GuiObject" and read(child, "Visible") ~= false then
						local m = if isPadded then size(child, inner) else firstSize(child, inner, true, true)
						local pos, anc =
							Values.dimensions(read(child, "Position")), Values.vector(read(child, "AnchorPoint"))
						farX = math.max(farX, dimension(pos.X, inner.width, scale) + (1 - anc.X) * m.width)
						farY = math.max(farY, dimension(pos.Y, inner.height, scale) + (1 - anc.Y) * m.height)
					end
				end
				return around(farX, farY)
			end
			local startW = if autoX then math.max(rect.width, intrinsicW + paddingX) else rect.width
			local startH = if autoY then math.max(rect.height, intrinsicH + paddingY) else rect.height
			local fX, fY = reach(
				limited(
					box(
						if autoX then math.max(0, authored.X.Offset) * scale else rect.width,
						if autoY then math.max(0, authored.Y.Offset) * scale else rect.height,
						scale
					)
				),
				false
			)
			local basis = box(
				if autoX then math.max(startW, fX) else startW,
				if autoY then math.max(startH, fY) else startH,
				scale
			)
			local ref = limited(basis)
			local sX, sY = reach(ref, true)
			rect.width = if autoX then math.max(basis.width, sX) else basis.width
			rect.height = if autoY then math.max(basis.height, sY) else basis.height
			setBasis(object, ref.width, ref.height)
			return rect
		end
		for _, child in object:GetChildren() do
			if child:IsA "GuiObject" and read(child, "Visible") ~= false then
				local pos, anc = Values.dimensions(read(child, "Position")), Values.vector(read(child, "AnchorPoint"))
				local cs = size(child, content)
				if list then
					intrinsicW = if horizontal then intrinsicW + cs.width else math.max(intrinsicW, cs.width)
					intrinsicH = if horizontal then math.max(intrinsicH, cs.height) else intrinsicH + cs.height
				else
					intrinsicW = math.max(intrinsicW, pos.X.Offset * scale + (1 - anc.X) * cs.width)
					intrinsicH = math.max(intrinsicH, pos.Y.Offset * scale + (1 - anc.Y) * cs.height)
				end
				count += 1
			end
		end
		if list then
			if horizontal then
				intrinsicW += math.max(0, count - 1) * gap
				if autoY and not autoX and read(list, "Wraps") ~= true then
					intrinsicH = List.measure(list, content, read, measuredSize, reflowSize).height
				end
			else
				intrinsicH += math.max(0, count - 1) * gap
			end
		end
		if bounds and count == 0 then
			local wide = naturalExtent(intrinsicW, paddingX, scale)
			if maxSz then
				wide = math.min(wide, maxSz.X)
			end
			local tall = naturalExtent(intrinsicH, paddingY, scale)
			rect.naturalWidth, rect.naturalHeight = wide, tall
			grow(Float.f32(wide * Float.f32(scale)), Float.f32(tall * Float.f32(scale)))
		else
			grow(around(intrinsicW, intrinsicH))
		end
		if autoY and widthOverride ~= nil and isText(object) and maxSz then
			rect.height = math.min(rect.height, maxSz.Y * scale)
		end
		return rect
	end

	local function unchangedSince(object: Instance, parent: Rectangle, placed: Rectangle?, around: { Turn }): boolean
		local stamp, epoch = environment.layoutStamp(object), environment.layoutEpoch()
		local proj: unknown = if validated[object] and validated[object].projected
			then validationProjection or false
			else false
		local expected = 15 + #around * 3
		local prev = placedTrees[object]
		if
			prev ~= nil
			and #prev == expected
			and prev[1] == stamp
			and prev[2] == epoch
			and prev[3] == proj
			and prev[4] == parent.x
			and prev[5] == parent.y
			and prev[6] == parent.width
			and prev[7] == parent.height
			and prev[8] == parent.scale
			and prev[9] == (parent.roomWidth or false)
			and prev[10] == (parent.roomHeight or false)
			and prev[11] == (if placed then placed.x else false)
			and prev[12] == (if placed then placed.y else false)
			and prev[13] == (if placed then placed.width else false)
			and prev[14] == (if placed then placed.height else false)
			and prev[15] == (if placed then placed.scale else false)
		then
			local same = true
			for i, turn in around do
				local base = 15 + (i - 1) * 3
				if prev[base + 1] ~= turn.x or prev[base + 2] ~= turn.y or prev[base + 3] ~= turn.angle then
					same = false
					break
				end
			end
			if same then
				return true
			end
		end
		local key: { unknown } = {
			stamp,
			epoch,
			proj,
			parent.x,
			parent.y,
			parent.width,
			parent.height,
			parent.scale,
			parent.roomWidth or false,
			parent.roomHeight or false,
			if placed then placed.x else false,
			if placed then placed.y else false,
			if placed then placed.width else false,
			if placed then placed.height else false,
			if placed then placed.scale else false,
		}
		for _, turn in around do
			table.insert(key, turn.x)
			table.insert(key, turn.y)
			table.insert(key, turn.angle)
		end
		placedTrees[object] = key
		return false
	end

	size = function(object: Instance, parent: Rectangle, widthOverride: number?): Rectangle
		local cache = measurements
		local stamp, epoch = environment.layoutStamp(object), environment.layoutEpoch()
		if cache == nil then
			local kept = keptSizes[object]
			if kept ~= nil and kept.stamp == stamp and kept.epoch == epoch then
				for _, entry in kept.entries do
					if asked(entry.question, parent, widthOverride) then
						for _, write in entry.writes do
							bases[write.object] = write.value
						end
						return table.clone(entry.value)
					end
				end
			end
			return calculateSize(object, parent, widthOverride)
		end
		local entries = cache[object]
		if entries then
			for _, entry in entries do
				if asked(entry.question, parent, widthOverride) then
					for index = entry.first, entry.last do
						local write = basisWrites[index]
						bases[write.object] = write.value
						table.insert(basisWrites, write)
					end
					return table.clone(entry.value)
				end
			end
		else
			entries = {}
			cache[object] = entries
		end
		local question = { parent = table.clone(parent), override = widthOverride }
		local kept = keptSizes[object]
		if kept == nil or kept.stamp ~= stamp or kept.epoch ~= epoch then
			kept = { stamp = stamp, epoch = epoch, entries = {} }
			keptSizes[object] = kept
		end
		local first = #basisWrites + 1
		for _, entry in kept.entries do
			if asked(entry.question, parent, widthOverride) then
				for _, write in entry.writes do
					bases[write.object] = write.value
					table.insert(basisWrites, write)
				end
				table.insert(entries, { question = question, value = entry.value, first = first, last = #basisWrites })
				return table.clone(entry.value)
			end
		end
		local value = calculateSize(object, parent, widthOverride)
		local writes = table.move(basisWrites, first, #basisWrites, 1, {})
		table.insert(entries, { question = question, value = table.clone(value), first = first, last = #basisWrites })
		table.insert(kept.entries, { question = question, value = table.clone(value), writes = writes })
		return value
	end

	local turns: { [Instance]: { Turn } } = {}
	local frames: { [Instance]: Rectangle } = {}
	local scrollingGeometry: { [Instance]: { [string]: Vector } } = {}
	setmetatable(turns, WEAK_KEYS)
	setmetatable(frames, WEAK_KEYS)
	setmetatable(scrollingGeometry, WEAK_KEYS)
	local step: (Instance?) -> ()
	local attached: Controller
	local selectionScroll = SelectionScroll.attach(environment, read, vector, function(object)
		return frames[object] ~= nil
	end, function()
		step()
	end)
	local function scrollingBounds(object: Instance): { [string]: Vector }
		local bounds: { [string]: Vector } = {}
		for _, property in SCROLL_PROPS do
			local ok, value = pcall(environment.propertyOf, object, property)
			bounds[property] = if value == nil or not ok then ZERO_VEC else Values.vector(value)
		end
		return bounds
	end
	local function validateRoot(root: Instance)
		local parent = environment.parentOf(root)
		validate(
			root,
			if parent and environment.isA(parent, "GuiObject") then enum(parent, "AutomaticSize", "None") else "None"
		)
	end

	local function measure(target: Instance?)
		local roots = options.roots()
		if target then
			local ancestry: { [Instance]: boolean } = {}
			local current: Instance? = target
			while current do
				ancestry[current] = true
				current = environment.parentOf(current)
			end
			local affected: { Instance } = {}
			for _, root in roots do
				if ancestry[root] then
					table.insert(affected, root)
				end
			end
			roots = affected
		end
		validationProjection = if options.projection then options.projection.revision() else nil
		for _, root in roots do
			selectionScroll.watch(root)
			validateRoot(root)
		end
		local viewport = options.viewport()
		local origin = if options.origin then options.origin() else ZERO_VEC
		local screen: Rectangle = { x = origin.X, y = origin.Y, width = viewport.X, height = viewport.Y, scale = 1 }
		local function area(object: Instance, parent: Rectangle): Rectangle
			local proj = projected[object]
			if proj then
				return { x = proj.x, y = proj.y, width = proj.width, height = proj.height, scale = 1 }
			end
			if options.screenArea and object:IsA "ScreenGui" then
				local found = options.screenArea(object)
				return { x = found.x, y = found.y, width = found.width, height = found.height, scale = 1 }
			end
			return parent
		end
		type Canvas = { content: Rectangle, window: Vector, canvas: Vector, position: Vector }
		local function canvasOf(object: Instance, rect: Rectangle, parent: Rectangle): Canvas
			local scale = rect.scale
			local thickness = (num(object, "ScrollBarThickness", 12) + num(object, "BorderSizePixel", 1)) * scale
			local direction = enum(object, "ScrollingDirection", "XY")
			local alongX, alongY = direction ~= "Y", direction ~= "X"
			local authored = Values.dimensions(read(object, "CanvasSize"))
			local pScale = math.max(parent.scale, 0.000001)
			local authoredX = dimension(authored.X, parent.width, parent.scale) * scale / pScale
			local authoredY = dimension(authored.Y, parent.height, parent.scale) * scale / pScale
			local automatic = enum(object, "AutomaticCanvasSize", "None")
			local insetX = enum(object, "VerticalScrollBarInset", "None")
			local insetY = enum(object, "HorizontalScrollBarInset", "None")
			local function reserve(mode: string, shown: boolean): number
				return if mode == "Always" or (mode == "ScrollBar" and shown) then thickness else 0
			end
			local function extent(w: number, h: number): (number, number)
				if automatic == "None" then
					return 0, 0
				end
				local inner = inset(object, { x = 0, y = 0, width = w, height = h, scale = scale })
				local padX, padY = w - inner.width, h - inner.height
				local grid = object:FindFirstChildWhichIsA "UIGridLayout"
				if grid then
					local m = Grid.measure(grid, inner, read)
					return m.width + padX, m.height + padY
				end
				local list = object:FindFirstChildWhichIsA "UIListLayout"
				if list then
					local m = List.measure(list, inner, read, measuredSize, reflowSize)
					return m.width + padX, m.height + padY
				end
				local farX, farY = 0, 0
				for _, child in object:GetChildren() do
					if child:IsA "GuiObject" and read(child, "Visible") ~= false then
						local m = size(child, inner)
						local pos, anc =
							Values.dimensions(read(child, "Position")), Values.vector(read(child, "AnchorPoint"))
						farX = math.max(farX, dimension(pos.X, inner.width, scale) + (1 - anc.X) * m.width)
						farY = math.max(farY, dimension(pos.Y, inner.height, scale) + (1 - anc.Y) * m.height)
					end
				end
				return farX + padX, farY + padY
			end
			local showX, showY, canvasX, canvasY = false, false, 0, 0
			for _ = 1, 3 do
				canvasX = math.max(authoredX, rect.width - reserve(insetX, showY))
				canvasY = math.max(authoredY, rect.height - reserve(insetY, showX))
				local cx, cy = extent(canvasX, canvasY)
				if automatic == "X" or automatic == "XY" then
					canvasX = math.max(canvasX, cx)
				end
				if automatic == "Y" or automatic == "XY" then
					canvasY = math.max(canvasY, cy)
				end
				local nextY = alongY and canvasY > rect.height - reserve(insetY, showX)
				local nextX = alongX and canvasX > rect.width - reserve(insetX, showY)
				if nextX == showX and nextY == showY then
					break
				end
				showX, showY = nextX, nextY
			end
			local requested = Values.vector(read(object, "CanvasPosition"))
			local position = {
				X = math.clamp(requested.X, 0, math.max(0, canvasX - (rect.width - reserve(insetX, showY)))),
				Y = math.clamp(requested.Y, 0, math.max(0, canvasY - (rect.height - reserve(insetY, showX)))),
			}
			return {
				content = inset(object, {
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
		local function validateScrollingGeometry(object: Instance, rect: Rectangle, scrolled: Canvas)
			local requested, pos = Values.vector(read(object, "CanvasPosition")), scrolled.position
			if pos.X == requested.X and pos.Y == requested.Y then
				return
			end
			local supplied, previous = scrollingBounds(object), scrollingGeometry[object]
			local computed = {
				AbsoluteSize = { X = rect.width, Y = rect.height },
				AbsoluteWindowSize = scrolled.window,
				AbsoluteCanvasSize = scrolled.canvas,
			}
			local stale: { string }, details: { string } = {}, {}
			for _, property in SCROLL_PROPS do
				local value, prev = supplied[property], if previous then previous[property] else ZERO_VEC
				if value.X ~= prev.X or value.Y ~= prev.Y then
					table.insert(stale, property)
				end
				local nextVal = computed[property]
				table.insert(details, `{property}=({value.X}, {value.Y}), computed=({nextVal.X}, {nextVal.Y})`)
			end
			if #stale > 0 then
				unsupported(
					object,
					"layout-owned scrolling geometry before clamping CanvasPosition; stale/poked "
						.. table.concat(stale, ", ")
						.. "; "
						.. table.concat(details, "; ")
						.. `; CanvasPosition=({requested.X}, {requested.Y}), computed=({pos.X}, {pos.Y}); author Size and CanvasSize or exclude the poked frame from layout roots`
				)
			end
		end
		local publications: { () -> () } = {}
		local function withhold(object: Instance, classes: { string }, reason: string)
			table.insert(publications, function()
				for _, class in classes do
					if object:IsA(class) then
						for _, property in MEASURED[class] do
							environment.withhold(object, property, reason)
						end
					end
				end
			end)
		end
		local withholdChildren: (Instance, string) -> ()
		local function withholdTree(object: Instance, reason: string)
			withhold(object, EVERY, reason)
			table.insert(publications, function()
				frames[object], turns[object], scrollingGeometry[object] = nil, nil, nil
			end)
			withholdChildren(object, reason)
		end
		withholdChildren = function(object: Instance, reason: string)
			for _, child in object:GetChildren() do
				placedTrees[child] = nil
				withholdTree(child, reason)
			end
		end
		local function queueFrame(object: Instance, parent: Rectangle, rect: Rectangle, around: { Turn })
			local ok, bounds = pcall(textBounds, object, parent, rect, nil, nil)
			if not ok then
				withhold(object, TEXTS, refusalOf(bounds))
				bounds = nil
			end
			table.insert(publications, function()
				if bounds then
					environment.publish(object, "TextBounds", vector(bounds.X, bounds.Y))
					environment.publish(object, "TextFits", bounds.fits)
				end
				local x, y, angle = rect.x + rect.width / 2, rect.y + rect.height / 2, 0
				for _, turn in around do
					x, y = rotate(x, y, turn, 1)
					angle += turn.angle
				end
				frames[object], turns[object] = rect, around
				environment.publish(object, "AbsolutePosition", vector(x - rect.width / 2, y - rect.height / 2))
				environment.publish(object, "AbsoluteSize", vector(rect.width, rect.height))
				if object:IsA "GuiObject" then
					environment.publish(object, "AbsoluteRotation", angle + num(object, "Rotation", 0))
				end
			end)
		end
		local function place(object: Instance, parent: Rectangle, placed: Rectangle?): Rectangle
			local rect = placed or size(object, parent)
			if placed and isText(object) and read(object, "TextWrapped") == true and growthOf(object) ~= "None" then
				local list = if object.Parent then object.Parent:FindFirstChildWhichIsA "UIListLayout" else nil
				local dir = if list then enum(list, "FillDirection", "Vertical") else ""
				local reflowed = list ~= nil
					and (
						dir == "Horizontal"
						or (
							dir == "Vertical"
							and read(list, "Wraps") ~= true
							and enum(list, "HorizontalFlex", "None") == "Fill"
						)
					)
				if not reflowed and placed.width ~= size(object, parent).width then
					unsupported(object, "wrapped automatic text with an unmodeled flexed width")
				end
			end
			if placed == nil then
				local pos, anc = Values.dimensions(read(object, "Position")), Values.vector(read(object, "AnchorPoint"))
				rect.x = parent.x + dimension(pos.X, parent.width, parent.scale) - anc.X * rect.width
				rect.y = parent.y + dimension(pos.Y, parent.height, parent.scale) - anc.Y * rect.height
			end
			return rect
		end
		local function arrange(object: Instance, content: Rectangle): { [Instance]: Rectangle }
			local grid = object:FindFirstChildWhichIsA "UIGridLayout"
			local list = if grid then nil else object:FindFirstChildWhichIsA "UIListLayout"
			local placements: { [Instance]: Rectangle } = {}
			if grid then
				local m = Grid.measure(grid, content, read)
				for _, item in m.items do
					placements[item.object] = item.rectangle
				end
				table.insert(publications, function()
					environment.publish(grid, "AbsoluteContentSize", vector(m.width, m.height))
					environment.publish(grid, "AbsoluteCellSize", vector(m.cellWidth, m.cellHeight))
					environment.publish(grid, "AbsoluteCellCount", vector(m.columns, m.rows))
				end)
			elseif list then
				local m = List.measure(list, content, read, measuredSize, reflowSize)
				for _, item in m.items do
					placements[item.object] = item.rectangle
				end
				table.insert(publications, function()
					environment.publish(list, "AbsoluteContentSize", vector(m.width, m.height))
				end)
			end
			return placements
		end
		local visit: (Instance, Rectangle, Rectangle?, { Turn }) -> ()
		visit = function(object: Instance, parent: Rectangle, placed: Rectangle?, around: { Turn })
			if projected[object] == false then
				return
			end
			if object:IsA "LayerCollector" then
				around = {}
			end
			if unchangedSince(object, parent, placed, around) then
				return
			end
			local rect = area(object, parent)
			if object:IsA "GuiObject" then
				local ok, found = pcall(place, object, parent, placed)
				if not ok then
					withholdTree(object, refusalOf(found))
					return
				end
				rect = found
				queueFrame(object, parent, rect, around)
				local angle = num(object, "Rotation", 0)
				if angle ~= 0 then
					local inner = table.clone(around)
					table.insert(inner, 1, { x = rect.x + rect.width / 2, y = rect.y + rect.height / 2, angle = angle })
					around = inner
				end
			elseif object:IsA "ScreenGui" or object:IsA "BillboardGui" then
				queueFrame(object, parent, rect, around)
			end
			local basis = bases[object]
			local content = contentOf(
				object,
				parent,
				if basis
					then { x = rect.x, y = rect.y, width = basis.width, height = basis.height, scale = rect.scale }
					else rect
			)
			if object:IsA "ScrollingFrame" then
				local ok, scrolled = pcall(canvasOf, object, rect, parent)
				if not ok then
					local reason = refusalOf(scrolled)
					withhold(object, SCROLL_CLASSES, reason)
					table.insert(publications, function()
						scrollingGeometry[object] = scrollingBounds(object)
					end)
					withholdChildren(object, reason)
					return
				end
				validateScrollingGeometry(object, rect, scrolled)
				content = scrolled.content
				table.insert(publications, function()
					environment.publish(object, "AbsoluteWindowSize", vector(scrolled.window.X, scrolled.window.Y))
					environment.publish(object, "AbsoluteCanvasSize", vector(scrolled.canvas.X, scrolled.canvas.Y))
					local requested = Values.vector(read(object, "CanvasPosition"))
					if requested.X ~= scrolled.position.X or requested.Y ~= scrolled.position.Y then
						environment.publish(object, "CanvasPosition", vector(scrolled.position.X, scrolled.position.Y))
					end
					scrollingGeometry[object] = scrollingBounds(object)
				end)
			end
			local ok, placements = pcall(arrange, object, content)
			if not ok then
				withholdChildren(object, refusalOf(placements))
				return
			end
			for _, child in object:GetChildren() do
				visit(child, content, placements[child], around)
			end
		end
		measurements = {}
		local ok, failure = pcall(function()
			for _, root in roots do
				visit(root, screen, nil, {})
			end
		end)
		measurements = nil
		table.clear(basisWrites)
		if not ok then
			error(failure, 0)
		end
		local before = environment.revision()
		environment.publishTogether(function()
			for _, publish in publications do
				publish()
			end
		end)
		if environment.revision() ~= before then
			table.clear(placedTrees)
			step(target)
		end
	end

	local measuring, pending, pendingAll = false, false, false
	local settledAt: number?, settledProjection: number? = nil, nil
	local settledX, settledY, settledRoots = 0, 0, 0
	step = function(target: Instance?)
		pending = true
		if measuring then
			pendingAll = true
			return
		end
		local viewport, rootCount = options.viewport(), #options.roots()
		local projRev = if options.projection then options.projection.revision() else nil
		local before, publishedBefore = environment.revision()
		local busy = attached.busy ~= nil and attached.busy()
		if
			not busy
			and settledAt == before
			and settledX == viewport.X
			and settledY == viewport.Y
			and settledRoots == rootCount
			and settledProjection == projRev
		then
			pending = false
			return
		end
		settledAt, measuring = nil, true
		local passes = 0
		repeat
			passes += 1
			pending = false
			if pendingAll then
				target, pendingAll = nil, false
			end
			local ok, problem = pcall(measure, target)
			if not ok then
				table.clear(placedTrees)
				measuring = false
				error(problem, 0)
			end
		until not pending or passes == PASSES_PER_STEP
		measuring = false
		local after, publishedAfter = environment.revision()
		if target == nil and not busy and after == before and publishedAfter == publishedBefore then
			settledAt, settledX, settledY, settledRoots, settledProjection =
				after, viewport.X, viewport.Y, rootCount, projRev
		end
	end

	local function objectsAtPosition(
		root: Instance,
		rawX: number,
		rawY: number,
		candidates: { Instance }?
	): { Instance }
		assert(
			rawX == rawX and rawY == rawY and math.abs(rawX) < math.huge and math.abs(rawY) < math.huge,
			"hit testing requires finite coordinates"
		)
		local x, y = math.floor(rawX + 0.5), math.floor(rawY + 0.5)
		local wanted: { [Instance]: boolean }?, candidateSet: { [Instance]: boolean }? = nil, nil
		if candidates then
			local nodes: { [Instance]: boolean }, targets: { [Instance]: boolean } = {}, {}
			for _, candidate in candidates do
				if not environment.isAlive(candidate) then
					continue
				end
				targets[candidate] = true
				local current: Instance? = candidate
				while current and not nodes[current] do
					nodes[current] = true
					current = environment.parentOf(current)
				end
			end
			if not nodes[root] then
				return {}
			end
			wanted, candidateSet = nodes, targets
		else
			validationProjection = if options.projection then options.projection.revision() else nil
			validateRoot(root)
		end
		type Order = { z: number, index: number }
		type Hit = {
			object: Instance,
			screen: Instance,
			order: number,
			display: number,
			mode: string,
			z: number,
			index: number,
			path: { Order },
		}
		local hits: { Hit }, screenOrders: { [Instance]: number } = {}, {}
		local index, path: { Order } = 0, {}
		local function contains(object: Instance, ownRotation: number): boolean
			local frame, around = frames[object], turns[object]
			if frame and around and (#around > 0 or ownRotation ~= 0) then
				local px, py = x, y
				for ordinal = #around, 1, -1 do
					px, py = rotate(px, py, around[ordinal], -1)
				end
				if ownRotation ~= 0 then
					px, py = rotate(
						px,
						py,
						{ x = frame.x + frame.width / 2, y = frame.y + frame.height / 2, angle = ownRotation },
						-1
					)
				end
				return frame.width > 0
					and frame.height > 0
					and px >= frame.x
					and py >= frame.y
					and px <= frame.x + frame.width
					and py <= frame.y + frame.height
			end
			local at, sz =
				Values.vector(environment.propertyOf(object, "AbsolutePosition")),
				Values.vector(environment.propertyOf(object, "AbsoluteSize"))
			assert(at ~= nil and sz ~= nil, "hit testing requires published layout")
			return sz.X > 0 and sz.Y > 0 and x >= at.X and y >= at.Y and x <= at.X + sz.X and y <= at.Y + sz.Y
		end
		local visit: (Instance, Instance?, number, boolean) -> ()
		visit = function(object: Instance, screen: Instance?, sibling: number, clipped: boolean)
			local savedPath: { Order }? = nil
			if object:IsA "ScreenGui" then
				if read(object, "Enabled") == false then
					return
				end
				screen, savedPath, path = object, path, {}
			elseif object:IsA "LayerCollector" then
				if read(object, "Enabled") == false then
					return
				end
				unsupported(object, object.ClassName .. " hit testing")
			end
			local pushed = false
			if object:IsA "GuiObject" then
				if read(object, "Visible") == false then
					if savedPath then
						path = savedPath
					end
					return
				end
				if screen == nil then
					unsupported(object, "hit testing outside ScreenGui")
				end
				index += 1
				local z = num(object, "ZIndex", 1)
				table.insert(path, { z = z, index = sibling })
				pushed = true
				local ownRotation, around = num(object, "Rotation", 0), turns[object]
				local clips = read(object, "ClipsDescendants") == true
					and ownRotation == 0
					and not (around ~= nil and #around > 0)
				local wanting = candidateSet == nil or candidateSet[object] == true
				local inside = not clipped and (wanting or clips) and contains(object, ownRotation)
				if inside and wanting then
					local owner = assert(screen)
					local mode = enum(owner, "ZIndexBehavior", "Sibling")
					if mode ~= "Sibling" and mode ~= "Global" then
						unsupported(object, "ZIndexBehavior." .. mode)
					end
					local order = screenOrders[owner]
					if order == nil then
						order = environment.descendantOrderOf(root, owner) or 0
						screenOrders[owner] = order
					end
					table.insert(hits, {
						object = object,
						screen = owner,
						order = order,
						display = num(owner, "DisplayOrder", 0),
						mode = mode,
						z = z,
						index = index,
						path = table.clone(path),
					})
				end
				clipped = clipped or clips and not inside
			end
			local folder = object:IsA "Folder"
			local nonGuiContainer = not object:IsA "GuiObject" and not object:IsA "ScreenGui" and not folder
			local required = wanted
			for ordinal, child in object:GetChildren() do
				if required and not required[child] then
					continue
				end
				if child:IsA "GuiObject" and nonGuiContainer then
					unsupported(child, "non-GuiObject hit-testing parent")
				end
				visit(child, screen, if folder then sibling + ordinal / 1000 else ordinal, clipped)
			end
			if pushed then
				table.remove(path)
			end
			if savedPath then
				path = savedPath
			end
		end
		visit(root, nil, 1, false)
		table.sort(hits, function(a: Hit, b: Hit): boolean
			if a.display ~= b.display then
				return a.display > b.display
			end
			if a.screen ~= b.screen then
				return a.order > b.order
			end
			if a.mode == "Global" then
				return if a.z ~= b.z then a.z > b.z else a.index > b.index
			end
			for ordinal = 1, math.min(#a.path, #b.path) do
				local f, s = a.path[ordinal], b.path[ordinal]
				if f.z ~= s.z then
					return f.z > s.z
				end
				if f.index ~= s.index then
					return f.index > s.index
				end
			end
			return #a.path > #b.path
		end)
		local result: { Instance } = {}
		for i, hit in hits do
			result[i] = hit.object
		end
		return result
	end

	local controller: Controller = {
		step = function()
			step(nil)
		end,
		flush = function(object: Instance)
			step(object)
		end,
		busy = nil,
		objectsAtPosition = objectsAtPosition,
		close = selectionScroll.close,
	}
	attached = controller
	return attached
end

return { attach = attach, MEASURED = MEASURED }
