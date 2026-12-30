--!strict

local Environment = require "./environment"
local Datatypes = require "./datatypes"
local Grid = require "./ui-grid-layout"
local Hits = require "./ui-layout-hits"
local Reading = require "./ui-layout-reader"
local Scroll = require "./ui-layout-scroll"
local Size = require "./ui-layout-size"
local Text = require "./ui-layout-text"
local Values = require "./ui-values"
local SelectionScroll = require "./ui-selection-scroll"
local Projection = require "./ui-projection"

type Instance = Environment.Instance
type Vector = Reading.Vector
type Rectangle = Reading.Rectangle
type Turn = Hits.Turn
type Validated = { stamp: number, epoch: number, automatic: string, projected: boolean, projection: number? }
type Placed = {
	stamp: number,
	epoch: number,
	projection: number?,
	parent: Rectangle,
	rect: Rectangle?,
	around: { Turn },
}
export type ProjectionHost = Projection.Host
export type Options = Reading.Options
export type Controller = {
	step: () -> (),
	flush: (Instance) -> (),
	busy: (() -> boolean)?,
	objectsAtPosition: Hits.Test,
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
local ZERO_VEC: Vector = { X = 0, Y = 0 }
local EVERY: { string } = {}
for class in MEASURED do
	table.insert(EVERY, class)
end
local PASSES_PER_STEP = 64
local isText, refusalOf = Reading.isText, Reading.refusalOf
local refuseIf, unsupported = Reading.refuseIf, Reading.unsupported

local function sameRectangle(left: Rectangle?, right: Rectangle?): boolean
	if left == nil or right == nil then
		return left == right
	end
	return left.x == right.x
		and left.y == right.y
		and left.width == right.width
		and left.height == right.height
		and left.scale == right.scale
		and left.roomWidth == right.roomWidth
		and left.roomHeight == right.roomHeight
end

local function sameTurns(left: { Turn }, right: { Turn }): boolean
	for index, turn in left do
		local other = right[index]
		if other == nil or turn.x ~= other.x or turn.y ~= other.y or turn.angle ~= other.angle then
			return false
		end
	end
	return #left == #right
end

local function attach(environment: Environment.Environment, options: Options): Controller
	local vector: (number, number) -> unknown = options.vector or Datatypes.Vector2.new
	local isA, childWhichIsA, childrenOf = environment.isA, environment.childWhichIsA, environment.childrenOf
	local storedOf = environment.storedOf
	local function publish(object: Instance, property: string, value: unknown)
		if storedOf(object, property) ~= value then
			environment.publish(object, property, value)
		end
	end
	local pool: { [number]: { [number]: unknown } } = {}
	local function pooled(x: number, y: number): unknown
		if x == 0 or y == 0 or x ~= x or y ~= y then
			return vector(x, y)
		end
		local column = pool[x] or {}
		pool[x] = column
		local found = column[y]
		if found == nil then
			found = vector(x, y)
			column[y] = found
		end
		return found
	end
	local function publishVector(object: Instance, property: string, x: number, y: number)
		if not Values.isVector(storedOf(object, property), x, y) then
			environment.publish(object, property, pooled(x, y))
		end
	end
	local reader = Reading.create(environment, options)
	local read, enum, num = reader.read, reader.enum, reader.num
	local textBounds = Text.create(options, reader)
	local sizing = Size.create(environment, reader, textBounds)
	local scrolling = Scroll.create(environment, reader, sizing)
	local placements = Values.weak<<Instance, Hits.Placement>>()
	local placedTrees = Values.weak<<Instance, Placed>>()
	local projected = Values.weak<<Instance, Projection.Area | false>>()
	local validated = Values.weak<<Instance, Validated>>()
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
		if isA(object, "BillboardGui") then
			projected[object] = Projection.resolve(object, read, options.projection) or false
		elseif isA(object, "LayerCollector") and not isA(object, "ScreenGui") then
			unsupported(object, object.ClassName)
		end
		local isGui = isA(object, "GuiObject")
		local childAutomatic = if isGui then enum(object, "AutomaticSize", "None") else "None"
		if isGui then
			num(object, "Rotation", 0)
			local parent = object.Parent
			if
				enum(object, "SizeConstraint", "RelativeXY") ~= "RelativeXY"
				and parent ~= nil
				and isA(parent, "GuiObject")
				and automatic ~= "None"
			then
				local authored = Values.dimensions(read(object, "Size"))
				refuseIf(authored.X.Scale ~= 0 or authored.Y.Scale ~= 0, object, "SizeConstraint under automatic size")
			end
			if childAutomatic ~= "None" and isText(object) and options.measureBounds == nil then
				unsupported(object, "AutomaticSize text measurement")
			end
		end
		refuseIf(isA(object, "StyleLink") and options.read == nil, object, "StyleLink without a styled property reader")
		refuseIf(isA(object, "UITableLayout") or isA(object, "UIPageLayout"), object, object.ClassName)
		if isA(object, "UIAspectRatioConstraint") then
			local ratio = num(object, "AspectRatio", 1)
			refuseIf(ratio <= 0 or ratio >= math.huge or ratio ~= ratio, object, "invalid aspect ratio")
			local parent = object.Parent
			if parent and isA(parent, "GuiObject") and enum(parent, "AutomaticSize", "None") ~= "None" then
				unsupported(parent, "aspect constraint with automatic size")
			end
		end
		local hasProjection = isA(object, "BillboardGui")
		for _, child in childrenOf(object) do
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

	local function unchangedSince(object: Instance, parent: Rectangle, rect: Rectangle?, around: { Turn }): boolean
		local stamp, epoch = environment.layoutStamp(object), environment.layoutEpoch()
		local known = validated[object]
		local projection = if known and known.projected then validationProjection else nil
		local previous: Placed? = placedTrees[object]
		if
			previous
			and previous.stamp == stamp
			and previous.epoch == epoch
			and previous.projection == projection
			and sameRectangle(previous.parent, parent)
			and sameRectangle(previous.rect, rect)
			and sameTurns(previous.around, around)
		then
			return true
		end
		placedTrees[object] =
			{ stamp = stamp, epoch = epoch, projection = projection, parent = parent, rect = rect, around = around }
		return false
	end

	local step: (Instance?) -> ()
	local attached: Controller
	local selectionScroll = SelectionScroll.attach(environment, read, vector, function(object)
		return placements[object] ~= nil
	end, function()
		step()
	end)
	local function validateRoot(root: Instance)
		local parent = environment.parentOf(root)
		validate(root, if parent and isA(parent, "GuiObject") then enum(parent, "AutomaticSize", "None") else "None")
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
			local found = projected[object] or nil
			if found == nil and options.screenArea and isA(object, "ScreenGui") then
				found = options.screenArea(object)
			end
			if found == nil then
				return parent
			end
			return { x = found.x, y = found.y, width = found.width, height = found.height, scale = 1 }
		end
		local publications: { () -> () } = {}
		local function withhold(object: Instance, classes: { string }, reason: string)
			table.insert(publications, function()
				for _, class in classes do
					if isA(object, class) then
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
				placements[object] = nil
				scrolling.forget(object)
			end)
			withholdChildren(object, reason)
		end
		withholdChildren = function(object: Instance, reason: string)
			for _, child in childrenOf(object) do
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
					publishVector(object, "TextBounds", bounds.X, bounds.Y)
					publish(object, "TextFits", bounds.fits)
				end
				local x, y, angle = rect.x + rect.width / 2, rect.y + rect.height / 2, 0
				for _, turn in around do
					x, y = Hits.rotate(x, y, turn, 1)
					angle += turn.angle
				end
				placements[object] = { frame = rect, around = around }
				publishVector(object, "AbsolutePosition", x - rect.width / 2, y - rect.height / 2)
				publishVector(object, "AbsoluteSize", rect.width, rect.height)
				if isA(object, "GuiObject") then
					publish(object, "AbsoluteRotation", angle + num(object, "Rotation", 0))
				end
			end)
		end
		local function place(object: Instance, parent: Rectangle, placed: Rectangle?): Rectangle
			local rect = placed or sizing.size(object, parent)
			if placed and isText(object) and read(object, "TextWrapped") == true then
				local growsX, growsY = reader.textGrowth(object)
				local list = if object.Parent then childWhichIsA(object.Parent, "UIListLayout") else nil
				local reflowed = list ~= nil
					and (
						enum(list, "FillDirection", "Vertical") == "Horizontal"
						or read(list, "Wraps") ~= true and enum(list, "HorizontalFlex", "None") == "Fill"
					)
				if (growsX or growsY) and not reflowed and placed.width ~= sizing.size(object, parent).width then
					unsupported(object, "wrapped automatic text with an unmodeled flexed width")
				end
			end
			if placed == nil then
				local pos, anc = Values.dimensions(read(object, "Position")), Values.vector(read(object, "AnchorPoint"))
				rect.x = parent.x + Reading.dimension(pos.X, parent.width, parent.scale) - anc.X * rect.width
				rect.y = parent.y + Reading.dimension(pos.Y, parent.height, parent.scale) - anc.Y * rect.height
			end
			return rect
		end
		local function arrange(object: Instance, content: Rectangle): { [Instance]: Rectangle }
			local grid = childWhichIsA(object, "UIGridLayout")
			local list = if grid then nil else childWhichIsA(object, "UIListLayout")
			local arranged: { [Instance]: Rectangle } = {}
			if grid then
				local m = Grid.measure(grid, content, read)
				for _, item in m.items do
					arranged[item.object] = item.rectangle
				end
				table.insert(publications, function()
					publishVector(grid, "AbsoluteContentSize", m.width, m.height)
					publishVector(grid, "AbsoluteCellSize", m.cellWidth, m.cellHeight)
					publishVector(grid, "AbsoluteCellCount", m.columns, m.rows)
				end)
			elseif list then
				local m = sizing.list(list, content)
				for _, item in m.items do
					arranged[item.object] = item.rectangle
				end
				table.insert(publications, function()
					publishVector(list, "AbsoluteContentSize", m.width, m.height)
				end)
			end
			return arranged
		end
		local visit: (Instance, Rectangle, Rectangle?, { Turn }) -> ()
		visit = function(object: Instance, parent: Rectangle, placed: Rectangle?, around: { Turn })
			if projected[object] == false then
				return
			end
			if isA(object, "LayerCollector") then
				around = {}
			end
			if unchangedSince(object, parent, placed, around) then
				return
			end
			local rect = area(object, parent)
			if isA(object, "GuiObject") then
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
					table.insert(inner, 1, Hits.turnOf(rect, angle))
					around = inner
				end
			elseif isA(object, "ScreenGui") or isA(object, "BillboardGui") then
				queueFrame(object, parent, rect, around)
			end
			local basis = sizing.basisOf(object)
			local content = reader.content(
				object,
				parent,
				if basis
					then { x = rect.x, y = rect.y, width = basis.width, height = basis.height, scale = rect.scale }
					else rect
			)
			if isA(object, "ScrollingFrame") then
				local ok, scrolled = pcall(scrolling.canvas, object, rect, parent)
				if not ok then
					local reason = refusalOf(scrolled)
					withhold(object, SCROLL_CLASSES, reason)
					table.insert(publications, function()
						scrolling.remember(object)
					end)
					withholdChildren(object, reason)
					return
				end
				scrolling.validate(object, rect, scrolled)
				content = scrolled.content
				table.insert(publications, function()
					publishVector(object, "AbsoluteWindowSize", scrolled.window.X, scrolled.window.Y)
					publishVector(object, "AbsoluteCanvasSize", scrolled.canvas.X, scrolled.canvas.Y)
					local requested = Values.vector(read(object, "CanvasPosition"))
					if requested.X ~= scrolled.position.X or requested.Y ~= scrolled.position.Y then
						environment.publish(object, "CanvasPosition", vector(scrolled.position.X, scrolled.position.Y))
					end
					scrolling.remember(object)
				end)
			end
			local ok, arranged = pcall(arrange, object, content)
			if not ok then
				withholdChildren(object, refusalOf(arranged))
				return
			end
			for _, child in childrenOf(object) do
				visit(child, content, arranged[child], around)
			end
		end
		sizing.remembering(function()
			for _, root in roots do
				visit(root, screen, nil, {})
			end
		end)
		local before = environment.revision()
		environment.publishTogether(function()
			for _, publication in publications do
				publication()
			end
		end)
		table.clear(pool)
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
		until options.manualFrames or not pending or passes == PASSES_PER_STEP
		measuring = false
		local after, publishedAfter = environment.revision()
		if target == nil and not busy and after == before and publishedAfter == publishedBefore then
			settledAt, settledX, settledY, settledRoots, settledProjection =
				after, viewport.X, viewport.Y, rootCount, projRev
		end
	end

	local controller: Controller = {
		step = function()
			step(nil)
		end,
		flush = function(object: Instance)
			step(object)
		end,
		busy = nil,
		objectsAtPosition = Hits.create(environment, reader, placements, function(root)
			validationProjection = if options.projection then options.projection.revision() else nil
			validateRoot(root)
		end),
		close = selectionScroll.close,
	}
	attached = controller
	return attached
end

return { attach = attach, MEASURED = MEASURED }
