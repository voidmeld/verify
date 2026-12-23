--!strict

local Environment = require "./environment"
local List = require "./ui-list-layout"
local Float = require "./datatypes/float"
local Values = require "./ui-values"

type Instance = Environment.Instance
type Dimension = { Scale: number, Offset: number }
export type Rectangle = List.Rectangle
export type Item = { object: Instance, rectangle: Rectangle, index: number }
export type Result = {
	items: { Item },
	columns: number,
	rows: number,
	cellWidth: number,
	cellHeight: number,
	width: number,
	height: number,
}

local function applyAspect(
	width: number,
	height: number,
	aspect: Instance,
	read: (Instance, string) -> unknown,
	validate: ((string) -> never)?
): (number, number)
	local ratio = Values.number(read(aspect, "AspectRatio"))
	if validate and (ratio <= 0 or ratio >= math.huge) then
		validate "invalid grid aspect ratio"
	end
	local kind = tostring(read(aspect, "AspectType")):match "([^%.]+)$"
	if kind == "FitWithinMaxSize" then
		width = math.min(width, height * ratio)
		return width, width / ratio
	elseif kind == "ScaleWithParentSize" or validate == nil then
		if tostring(read(aspect, "DominantAxis")):match "([^%.]+)$" == "Width" then
			return width, width / ratio
		end
		return height * ratio, height
	end
	if validate then
		validate "grid aspect type"
	end
	return width, height
end

local function measure(grid: Instance, content: Rectangle, read: (Instance, string) -> unknown): Result
	local function enum(property: string, fallback: string): string
		local value = read(grid, property)
		return if value == nil then fallback else tostring(value):match "([^%.]+)$" or fallback
	end
	local function unsupported(mechanism: string): never
		error("unsupported_ui_layout: " .. grid:GetFullName() .. " requires " .. mechanism, 0)
	end
	local function dim(unit: Dimension, extent: number): number
		return Float.f32(Float.f32(unit.Scale * extent) + Float.f32(unit.Offset * content.scale))
	end
	local authored, padding = Values.dimensions(read(grid, "CellSize")), Values.dimensions(read(grid, "CellPadding"))
	local cellW, cellH = dim(authored.X, content.width), dim(authored.Y, content.height)
	local gapX, gapY = dim(padding.X, content.width), dim(padding.Y, content.height)
	local aspect = grid:FindFirstChildWhichIsA "UIAspectRatioConstraint"
	if aspect then
		cellW, cellH = applyAspect(cellW, cellH, aspect, read, unsupported)
	end
	if cellW < 0 or cellH < 0 or gapX < 0 or gapY < 0 then
		unsupported "negative grid cells or grid padding"
	end
	local children = assert(grid.Parent):GetChildren()
	local horizontal = enum("FillDirection", "Horizontal") == "Horizontal"
	local stride = if horizontal then cellW + gapX else cellH + gapY
	local capacity = if stride == 0
		then math.max(1, #children)
		else math.max(1, math.floor((if horizontal then content.width + gapX else content.height + gapY) / stride))
	local limit = Values.number(read(grid, "FillDirectionMaxCells"))
	if limit > 0 then
		capacity = math.min(capacity, limit)
	end
	local function cellSpan(minimum: number, cell: number, gap: number): number
		if minimum <= cell then
			return 1
		end
		if cell + gap == 0 then
			unsupported "minimum size spanning zero-stride grid cells"
		end
		return math.max(1, math.ceil((minimum + gap) / (cell + gap)))
	end
	local items: { Item }, spans: { [Instance]: { columns: number, rows: number } } = {}, {}
	for index, child in children do
		if child:IsA "GuiObject" and read(child, "Visible") ~= false then
			local w: number, h: number, cols: number, rows: number = cellW, cellH, 1, 1
			local constraint = child:FindFirstChildWhichIsA "UISizeConstraint"
			if constraint then
				local mn, mx = Values.vector(read(constraint, "MinSize")), Values.vector(read(constraint, "MaxSize"))
				local minX, minY = mn.X * content.scale, mn.Y * content.scale
				if minX > cellW or minY > cellH then
					w, h = minX, minY
					cols = cellSpan(minX, cellW, gapX)
					rows = cellSpan(minY, cellH, gapY)
				else
					w = math.clamp(w, minX, mx.X * content.scale)
					h = math.clamp(h, minY, mx.Y * content.scale)
				end
			end
			local childAspect = child:FindFirstChildWhichIsA "UIAspectRatioConstraint"
			if childAspect then
				w, h = applyAspect(w, h, childAspect, read)
			end
			local scaler = child:FindFirstChildWhichIsA "UIScale"
			local scale = if scaler then Values.number(read(scaler, "Scale")) else 1
			spans[child] = { columns = cols, rows = rows }
			capacity = math.max(capacity, if horizontal then cols else rows)
			table.insert(items, {
				object = child,
				rectangle = { x = 0, y = 0, width = w * scale, height = h * scale, scale = content.scale * scale },
				index = index,
			})
		end
	end
	local order = enum("SortOrder", "Name")
	table.sort(items, function(left: Item, right: Item): boolean
		if order == "LayoutOrder" then
			local a, b =
				Values.number(read(left.object, "LayoutOrder")), Values.number(read(right.object, "LayoutOrder"))
			return if a == b then left.index < right.index else a < b
		end
		local a, b = tostring(left.object.Name), tostring(right.object.Name)
		return if a == b then left.index < right.index else a < b
	end)
	local occupied: { [number]: boolean } = {}
	local columns, rows, cursor = 0, 0, 0
	for _, item in items do
		local span = spans[item.object]
		local along, across =
			if horizontal then span.columns else span.rows, if horizontal then span.rows else span.columns
		while true do
			local main, cross = cursor % capacity, cursor // capacity
			local free = main + along <= capacity
			if free then
				for oy = 0, across - 1 do
					for ox = 0, along - 1 do
						if occupied[(cross + oy) * capacity + main + ox] then
							free = false
							break
						end
					end
					if not free then
						break
					end
				end
			end
			if free then
				for oy = 0, across - 1 do
					for ox = 0, along - 1 do
						occupied[(cross + oy) * capacity + main + ox] = true
					end
				end
				item.rectangle.x, item.rectangle.y =
					if horizontal then main else cross, if horizontal then cross else main
				columns = math.max(columns, item.rectangle.x + span.columns)
				rows = math.max(rows, item.rectangle.y + span.rows)
				cursor += along
				break
			end
			cursor += 1
		end
	end
	local width, height = columns * cellW + math.max(0, columns - 1) * gapX, rows * cellH + math.max(0, rows - 1) * gapY
	local xAlign, yAlign, corner =
		enum("HorizontalAlignment", "Left"), enum("VerticalAlignment", "Top"), enum("StartCorner", "TopLeft")
	local x = if xAlign == "Center"
		then (content.width - width) / 2
		elseif xAlign == "Right" then content.width - width
		else 0
	local y = if yAlign == "Center"
		then (content.height - height) / 2
		elseif yAlign == "Bottom" then content.height - height
		else 0
	for _, item in items do
		local span = spans[item.object]
		local col, row = item.rectangle.x, item.rectangle.y
		if corner == "TopRight" or corner == "BottomRight" then
			col = columns - col - span.columns
		end
		if corner == "BottomLeft" or corner == "BottomRight" then
			row = rows - row - span.rows
		end
		local allocW = span.columns * cellW + (span.columns - 1) * gapX
		local allocH = span.rows * cellH + (span.rows - 1) * gapY
		item.rectangle.x = content.x + x + col * (cellW + gapX) + (allocW - item.rectangle.width) / 2
		item.rectangle.y = content.y + y + row * (cellH + gapY) + (allocH - item.rectangle.height) / 2
	end
	return {
		items = items,
		columns = columns,
		rows = rows,
		cellWidth = cellW,
		cellHeight = cellH,
		width = width,
		height = height,
	}
end

return { measure = measure }
