--!strict

local Environment = require "./environment"
local List = require "./ui-list-layout"
local Float = require "./datatypes/float"
local Values = require "./ui-values"

type Instance = Environment.Instance
type Dimension = { Scale: number, Offset: number }
export type Rectangle = List.Rectangle
export type Item = List.Item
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
	elseif validate and kind ~= "ScaleWithParentSize" then
		validate "grid aspect type"
	end
	if tostring(read(aspect, "DominantAxis")):match "([^%.]+)$" == "Width" then
		return width, width / ratio
	end
	return height * ratio, height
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
	table.sort(
		items,
		List.byOrder(enum("SortOrder", "Name"), function(object)
			return Values.number(read(object, "LayoutOrder"))
		end)
	)
	local occupied: { [number]: boolean } = {}
	local columns, rows, cursor = 0, 0, 0
	for _, item in items do
		local span = spans[item.object]
		local along, across =
			if horizontal then span.columns else span.rows, if horizontal then span.rows else span.columns
		while true do
			local main, cross = cursor % capacity, cursor // capacity
			local cells: { number }, free = {}, main + along <= capacity
			for offset = 0, across * along - 1 do
				local cell = (cross + offset // along) * capacity + main + offset % along
				table.insert(cells, cell)
				free = free and not occupied[cell]
			end
			if free then
				for _, cell in cells do
					occupied[cell] = true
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
	local x = List.alignment(enum("HorizontalAlignment", "Left"), content.width, width)
	local y = List.alignment(enum("VerticalAlignment", "Top"), content.height, height)
	local corner = enum("StartCorner", "TopLeft")
	for _, item in items do
		local span = spans[item.object]
		local col, row = item.rectangle.x, item.rectangle.y
		col = if corner:find "Right$" then columns - col - span.columns else col
		row = if corner:find "^Bottom" then rows - row - span.rows else row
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
