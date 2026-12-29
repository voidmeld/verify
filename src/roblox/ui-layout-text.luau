--!strict

local Float = require "./datatypes/float"
local Values = require "./ui-values"
local Reading = require "./ui-layout-reader"

type Instance = Reading.Instance
type Rectangle = Reading.Rectangle
type HeightOf = (lines: number) -> number
export type Measurement = { X: number, Y: number, intrinsicX: number, intrinsicY: number, fits: boolean }
export type Bounds = (
	object: Instance,
	parent: Rectangle,
	rect: Rectangle,
	intrinsic: boolean?,
	growsX: boolean?
) -> Measurement?

local TALLEST, NO_ROOM = 100, -1
local BROKEN_ROOM = "RichText with TextWrapped in a width that is not a whole number of pixels"
local isText, refuseIf, unsupported = Reading.isText, Reading.refuseIf, Reading.unsupported

local function clippedHeight(heightOf: HeightOf, lines: number, room: number): number
	while lines > 1 and math.floor(heightOf(lines)) > room do
		lines -= 1
	end
	return math.floor(heightOf(lines))
end

local function strutOf(measure: Values.Measure, font: Values.Font, size: number): number
	return Values.vector((measure { Text = "", Font = font, Size = size, Width = 0, Gui = true })).Y
end

local function wordsFit(measure: Values.Measure, text: string, font: Values.Font, size: number, width: number): boolean
	for word in text:gmatch "[^ \n]+" do
		if Values.vector((measure { Text = word, Font = font, Size = size, Width = 0, Gui = true })).X > width then
			return false
		end
	end
	return true
end

local function create(options: Reading.Options, reader: Reading.Reader): Bounds
	local read, enum, num, within, room = reader.read, reader.enum, reader.num, reader.within, reader.room

	local function lineHeights(params: Values.TextParameters, strut: number, spacing: number): HeightOf
		local step = Float.f32(Float.f32(spacing) * strut)
		return function(count: number): number
			return if options.measureLineHeight
				then options.measureLineHeight(params, count, spacing)
				else Float.f32(strut + step * (count - 1))
		end
	end
	local function sizeRange(object: Instance): (number?, number)
		local constraint = object:FindFirstChildWhichIsA "UITextSizeConstraint"
		if constraint == nil then
			return nil, 100
		end
		local smallest = math.clamp(math.floor(num(constraint, "MinTextSize", 1)), 1, 100)
		return smallest, math.clamp(math.floor(num(constraint, "MaxTextSize", 100)), smallest, 100)
	end
	local function shownText(object: Instance): (string, boolean)
		local text = Values.string(read(object, "Text"))
		if text == "" and object:IsA "TextBox" then
			return Values.string(read(object, "PlaceholderText")), false
		end
		return text, read(object, "RichText") == true
	end

	local function scaledBounds(
		measure: Values.Measure,
		object: Instance,
		parent: Rectangle,
		rect: Rectangle,
		intrinsic: boolean?,
		autoX: boolean,
		autoY: boolean
	): Measurement
		local text, rich = shownText(object)
		refuseIf(rich and (autoX or autoY), object, "TextScaled with RichText and AutomaticSize")
		local contentWidth = within(object, rect, rect.width, true)
		local contentHeight = within(object, rect, rect.height, false)
		local function available(alongX: boolean, inner: number): number
			local found = room(object, parent, rect, alongX)
			if found <= 0 or found < inner then
				unsupported(object, "TextScaled with AutomaticSize in a parent with less room than its own size")
			end
			return found
		end
		local width = if autoX then available(true, contentWidth) else contentWidth
		local height = if autoY then available(false, contentHeight) else contentHeight
		local minimum, largest = sizeRange(object)
		local smallest = minimum or 1
		local font, spacing = Values.font(read(object, "FontFace")), Float.f32(num(object, "LineHeight", 1))
		local struts: { [number]: number } = {}
		local function strutAt(size: number): number
			local known = struts[size] or strutOf(measure, font, size)
			struts[size] = known
			return known
		end
		while largest > smallest and strutAt(largest) > TALLEST do
			largest -= 1
		end
		type Attempt = { width: number, ink: number, lines: number, whole: boolean, heightOf: HeightOf }
		local function attempt(size: number, limit: number): Attempt
			local params: Values.TextParameters =
				{ Text = text, Font = font, Size = size, Width = limit, RichText = rich, Gui = true }
			local strut = strutAt(size)
			local bounds, shape = measure(params)
			local measured = Values.vector(bounds)
			return {
				width = measured.X,
				ink = if shape then shape.ink else measured.X,
				lines = math.round(measured.Y / strut),
				whole = rich or (if shape then shape.whole else wordsFit(measure, text, font, size, limit)),
				heightOf = lineHeights(params, strut, spacing),
			}
		end
		local function fits(size: number, limit: number): boolean
			local tried = attempt(size, limit)
			return tried.whole and tried.ink <= limit and tried.heightOf(tried.lines) <= height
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

	local textBounds: Bounds
	local function measuredText(
		object: Instance,
		parent: Rectangle,
		rect: Rectangle,
		intrinsic: boolean?,
		growsX: boolean?
	): Measurement?
		local measure = options.measureBounds
		if measure == nil or not isText(object) then
			return nil
		end
		local automaticX, autoY = reader.textGrowth(object)
		local autoX = if growsX ~= nil then growsX else automaticX
		local wrapped = read(object, "TextWrapped") == true
		if wrapped and read(object, "TextScaled") == true then
			return scaledBounds(measure, object, parent, rect, intrinsic, autoX, autoY)
		end
		local rendered = math.floor(num(object, "TextSize", 14) * rect.scale)
		local smallest, largest = sizeRange(object)
		if smallest then
			rendered = math.clamp(rendered, smallest, largest)
		end
		refuseIf(rendered < 1 or rendered > 100, object, "out-of-range rendered text size")
		local contentWidth = within(object, rect, math.abs(rect.width), true)
		local contentHeight = within(object, rect, math.abs(rect.height), false)
		local maximum = reader.maximum(object)
		local function available(alongX: boolean): number
			if alongX and growsX then
				return room(object, parent, rect, true)
			end
			return if maximum == nil
				then math.huge
				else within(object, rect, (if alongX then maximum.X else maximum.Y) * rect.scale, alongX)
		end
		local roomX = if autoX then available(true) else contentWidth
		local roomY = if autoY then available(false) else contentHeight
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
			local natural = math.min(Values.vector((measure(params))).X, roomX)
			params.Width = if natural > 0 then natural else NO_ROOM
		end
		local strut = strutOf(measure, params.Font, rendered)
		local truncation = enum(object, "TextTruncate", "None")
		local truncated = truncation ~= "None" and not intrinsic
		local bounds, shape =
			measure(params, if wrapped or truncated then nil elseif autoX then roomX else contentWidth)
		local measured = Values.vector(bounds)
		if marked and math.ceil(params.Width) > params.Width then
			local whole = table.clone(params)
			whole.Width = math.ceil(params.Width)
			local wider = Values.vector((measure(whole)))
			refuseIf(wider.X ~= measured.X or wider.Y ~= measured.Y, object, BROKEN_ROOM)
		end
		local lines, lineHeight = math.round(measured.Y / strut), num(object, "LineHeight", 1)
		local step, height = Float.f32(Float.f32(lineHeight) * strut), lineHeights(params, strut, lineHeight)
		local fullHeight = height(lines)
		local availableHeight = if intrinsic and autoY then roomY else contentHeight
		local rich = truncated and marked
		local shownX, shownY, kept = measured.X, fullHeight, lines
		local respaced = rich and wrapped and lines > 1 and text:find "  " ~= nil
		while (wrapped or rich) and kept > 0 and 2 * strut + (kept - 2) * step > availableHeight do
			kept -= 1
		end
		local shortened = truncated and (kept < lines or measured.X > contentWidth)
		if shortened or truncated and respaced then
			if truncation == "SplitWord" and object:IsA "TextBox" then
				unsupported(object, "TextTruncate SplitWord in a TextBox on text that does not fit")
			elseif truncation == "SplitWord" and step ~= strut and shape and not shape.whole then
				unsupported(object, "TextTruncate SplitWord with LineHeight on a word wider than the label")
			end
			local shown: number?, count: number? = nil, nil
			if options.truncateBounds then
				local cut = table.clone(params)
				cut.Width = contentWidth
				shown, count = options.truncateBounds(cut, truncation, kept, wrapped)
			end
			refuseIf(shown == nil, object, "TextTruncate on text that does not fit")
			shownX = assert(shown)
			shownY = height(math.max(count or kept, 1))
			if wrapped and (count == nil or (count - 1) * step > availableHeight) then
				shownY = clippedHeight(height, count or lines, availableHeight)
			end
		elseif wrapped and not (marked and truncation == "None") and fullHeight > availableHeight then
			shownY = clippedHeight(height, lines, availableHeight)
		end
		local automatic = automaticX or autoY
		local fits = not shortened
			and measured.X <= roomX
			and (not wrapped and not marked and not automatic or fullHeight <= roomY)
		if automatic and not intrinsic then
			fits = assert(textBounds(object, parent, rect, true, growsX)).fits
		end
		return { X = shownX, Y = shownY, intrinsicX = measured.X, intrinsicY = fullHeight, fits = fits }
	end
	textBounds = function(object, parent, rect, intrinsic, growsX)
		local ok, result = pcall(measuredText, object, parent, rect, intrinsic, growsX)
		if ok then
			return result
		end
		local reason, name = Reading.refusalOf(result), object:GetFullName()
		error(if string.find(reason, name, 1, true) then reason else `{reason} ({name})`, 0)
	end
	return textBounds
end

return { create = create }
