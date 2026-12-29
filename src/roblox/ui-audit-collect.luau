--!strict

local Vm = require "./value"
local Audit = require "./ui-audit-dump"
local engineGlobals = require "./engine-globals/read"

export type Options = {
	game: unknown?,
	roots: { unknown }?,
	world: boolean?,
	device: string?,
	scale: number?,
	input: { string }?,
	safeArea: Audit.Rect?,
	safeAreaRoot: unknown?,
	topbarSafeArea: Audit.Rect?,
	topbarSafeAreaRoot: unknown?,
	maxElements: number?,
	stateStyled: ((instance: unknown) -> boolean)?,
	failureAttributes: { string }?,
}

local DIRECTIONS = { "Up", "Down", "Left", "Right" }
local lookup = Vm.value(function(object: { [string]: unknown }, key: string): unknown
	return object[key]
end)
assert(type(lookup) == "function")

local function read(object: unknown, key: string): unknown
	local ok, value = pcall(lookup, object, key)
	return if ok then value else nil
end
local function call(object: unknown, method: string, ...: unknown): (boolean, unknown, unknown)
	local cb = Vm.value(read(object, method))
	if type(cb) ~= "function" then
		return false, nil, nil
	end
	local ok, a, b = pcall(cb, object, ...)
	return ok, if ok then a else nil, if ok then b else nil
end
local function isA(object: unknown, class: string): boolean
	local ok, ans = call(object, "IsA", class)
	return ok and ans == true
end
local function styled(object: unknown, key: string): unknown
	local ok, value = call(object, "GetStyled", key)
	return if ok then value else read(object, key)
end
local function numberOf(v: unknown, fallback: number): number
	return if type(v) == "number" and v == v and math.abs(v) ~= math.huge then v else fallback
end
local function clamp01(v: unknown, fallback: number): number
	return math.clamp(numberOf(v, fallback), 0, 1)
end
local function vector(v: unknown): (number, number)
	return numberOf(read(v, "X"), 0), numberOf(read(v, "Y"), 0)
end
local function colorOf(v: unknown): Audit.Color
	return { r = numberOf(read(v, "R"), 0), g = numberOf(read(v, "G"), 0), b = numberOf(read(v, "B"), 0) }
end
local function textOf(v: unknown): string?
	return if type(v) == "string" then v else nil
end
local function filled(v: unknown): boolean
	return type(v) == "string" and v ~= ""
end
local function enumName(v: unknown): string?
	return textOf(read(v, "Name"))
end
local function children(object: unknown, method: string?): { unknown }
	local ok, list = call(object, method or "GetChildren")
	local items: { unknown } = {}
	for _, item in if ok and type(list) == "table" then list else {} do
		table.insert(items, item)
	end
	return items
end
local function fullName(object: unknown): string
	local ok, name = call(object, "GetFullName")
	return if ok and type(name) == "string" then name else textOf(read(object, "Name")) or "?"
end
local function offsetOf(udim: unknown, size: number): number
	return numberOf(read(udim, "Offset"), 0) + numberOf(read(udim, "Scale"), 0) * size
end
local function service(game: unknown, name: string): unknown
	local ok, found = call(game, "GetService", name)
	return if ok then found else nil
end

local function rendersSomething(object: unknown, depth: number): boolean
	if object == nil or depth > 3 then
		return false
	end
	if isA(object, "GuiObject") then
		if read(object, "Visible") == false then
			return false
		end
		if
			numberOf(read(object, "BackgroundTransparency"), 1) < 1
			or (filled(read(object, "Image")) and numberOf(read(object, "ImageTransparency"), 0) < 1)
		then
			return true
		end
	end
	for _, child in children(object) do
		if isA(child, "UIStroke") then
			if
				read(child, "Enabled") ~= false
				and numberOf(read(child, "Transparency"), 0) < 1
				and numberOf(read(child, "Thickness"), 1) > 0
			then
				return true
			end
		elseif rendersSomething(child, depth + 1) then
			return true
		end
	end
	return false
end

local function collect(options: Options?): Audit.Dump
	local given: Options = options or {}
	local game = if given.game ~= nil then given.game else engineGlobals().game
	local guiService, players, workspace =
		service(game, "GuiService"), service(game, "Players"), service(game, "Workspace")
	local _, playerGui = call(read(players, "LocalPlayer"), "FindFirstChildOfClass", "PlayerGui")
	local width, height = vector(read(read(workspace, "CurrentCamera"), "ViewportSize"))
	local insetOk, topLeft, bottomRight = call(guiService, "GetGuiInset")
	local insetLeft, insetTop, insetRight, insetBottom = 0, 0, 0, 0
	if insetOk then
		insetLeft, insetTop = vector(topLeft)
		insetRight, insetBottom = vector(bottomRight)
	end
	local maxElements = given.maxElements or 5000
	local defaultSelection = read(playerGui, "SelectionImageObject")

	local roots: { unknown } = if given.roots ~= nil then table.clone(given.roots) else {}
	if given.roots == nil then
		local function addLayers(items: { unknown }, ...: string)
			for _, item in items do
				for _, class in { ... } do
					if isA(item, class) then
						table.insert(roots, item)
					end
				end
			end
		end
		addLayers(children(playerGui), "LayerCollector")
		if #roots == 0 then
			addLayers(children(service(game, "StarterGui")), "LayerCollector")
		end
		if given.world == true then
			addLayers(children(workspace, "GetDescendants"), "SurfaceGui", "BillboardGui")
		end
	end

	local dumpRoots: { Audit.Root }, elements: { Audit.Element } = {}, {}
	local indexOf: { [unknown]: number }, pending: { { element: Audit.Element, instance: unknown } } = {}, {}
	local instances, truncated = 0, false

	local function rectOf(object: unknown, world: boolean): Audit.Rect
		local x, y = vector(read(object, "AbsolutePosition"))
		local w, h = vector(read(object, "AbsoluteSize"))
		return if world
			then { x = x, y = y, width = w, height = h }
			else { x = x + insetLeft, y = y + insetTop, width = w, height = h }
	end

	local function areaOf(area: Audit.Rect?, root: unknown): Audit.Rect?
		return area or (if root ~= nil then rectOf(root, false) else nil)
	end

	local function visit(
		object: unknown,
		rootIndex: number,
		world: boolean,
		parent: number?,
		shown: boolean,
		clip: Audit.Rect?,
		scrollClip: Audit.Rect?,
		opacity: number
	)
		for _, child in children(object) do
			instances += 1
			if isA(child, "GuiObject") then
				if #elements >= maxElements then
					truncated = true
					continue
				end
				local rect = rectOf(child, world)
				local visible = shown and read(child, "Visible") ~= false
				local gt = if isA(child, "CanvasGroup") then clamp01(styled(child, "GroupTransparency"), 0) else nil
				local childOpacity = opacity * (1 - (gt or 0))
				local idx = #elements + 1
				local element: Audit.Element = {
					groupTransparency = gt,
					opacity = childOpacity,
					index = idx,
					parent = parent,
					root = rootIndex,
					class = textOf(read(child, "ClassName")) or "GuiObject",
					path = fullName(child),
					rect = rect,
					rotation = numberOf(read(child, "AbsoluteRotation"), numberOf(read(child, "Rotation"), 0)),
					visible = visible,
					clip = clip,
					scrollClip = scrollClip,
					zIndex = numberOf(read(child, "ZIndex"), 1),
					order = idx,
					interactive = isA(child, "GuiButton") or isA(child, "TextBox"),
					selectable = read(child, "Selectable") == true,
					active = read(child, "Active") == true,
					interactable = read(child, "Interactable") ~= false,
					guiState = enumName(read(child, "GuiState")),
					next = {},
					selectionGroup = read(child, "SelectionGroup") == true,
					stops = {},
					background = {
						color = colorOf(styled(child, "BackgroundColor3")),
						transparency = clamp01(styled(child, "BackgroundTransparency"), 1),
					},
				}
				for _, dir in DIRECTIONS do
					if enumName(read(child, "SelectionBehavior" .. dir)) == "Stop" then
						table.insert(element.stops, string.lower(dir))
					end
				end
				if (isA(child, "ImageLabel") or isA(child, "ImageButton")) and filled(read(child, "Image")) then
					element.image = { transparency = clamp01(styled(child, "ImageTransparency"), 0) }
				end
				if isA(child, "TextLabel") or isA(child, "TextButton") or isA(child, "TextBox") then
					local bx, by = vector(read(child, "TextBounds"))
					local face, fits = styled(child, "FontFace"), read(child, "TextFits")
					element.text = {
						content = textOf(read(child, "ContentText")) or textOf(read(child, "Text")) or "",
						size = numberOf(styled(child, "TextSize"), 14),
						bounds = { width = bx, height = by },
						xAlignment = enumName(read(child, "TextXAlignment")),
						yAlignment = enumName(read(child, "TextYAlignment")),
						fits = if type(fits) == "boolean" then fits else nil,
						scaled = styled(child, "TextScaled") == true,
						wrapped = styled(child, "TextWrapped") == true,
						truncate = enumName(styled(child, "TextTruncate")),
						font = textOf(read(face, "Family")),
						bold = numberOf(read(read(face, "Weight"), "Value"), 400) >= 600,
						color = colorOf(styled(child, "TextColor3")),
						transparency = clamp01(styled(child, "TextTransparency"), 0),
					}
				end
				if element.interactive then
					local sel = read(child, "SelectionImageObject")
					if sel == nil then
						sel = defaultSelection
					end
					local auto, stateStyled = styled(child, "AutoButtonColor"), given.stateStyled
					element.focus = {
						selectionImage = if sel == nil
							then "default"
							elseif rendersSomething(sel, 0) then "visible"
							else "hidden",
						autoButtonColor = if type(auto) == "boolean" then auto else nil,
						hoverImage = filled(read(child, "HoverImage")),
						pressedImage = filled(read(child, "PressedImage")),
						stateStyled = stateStyled ~= nil and stateStyled(child) == true,
					}
				end
				elements[idx] = element
				indexOf[child] = idx
				table.insert(pending, { element = element, instance = child })
				local innerClip, innerScroll = clip, scrollClip
				if isA(child, "ScrollingFrame") then
					local wx, wy = vector(read(child, "AbsoluteWindowSize"))
					innerScroll = Audit.intersect(scrollClip, {
						x = rect.x,
						y = rect.y,
						width = if wx > 0 then wx else rect.width,
						height = if wy > 0 then wy else rect.height,
					})
				elseif read(child, "ClipsDescendants") == true or isA(child, "CanvasGroup") then
					innerClip = Audit.intersect(clip, rect)
				end
				visit(child, rootIndex, world, idx, visible, innerClip, innerScroll, childOpacity)
			elseif parent ~= nil and isA(child, "UIPadding") then
				local owner = elements[parent]
				owner.padding = {
					left = offsetOf(styled(child, "PaddingLeft"), owner.rect.width),
					top = offsetOf(styled(child, "PaddingTop"), owner.rect.height),
					right = offsetOf(styled(child, "PaddingRight"), owner.rect.width),
					bottom = offsetOf(styled(child, "PaddingBottom"), owner.rect.height),
				}
			elseif parent ~= nil and (isA(child, "UIListLayout") or isA(child, "UIGridLayout")) then
				local owner, direction = elements[parent], enumName(read(child, "FillDirection"))
				local list = isA(child, "UIListLayout")
				local padding = if list then styled(child, "Padding") else read(read(child, "CellPadding"), "X")
				local extent = if list and direction ~= "Horizontal" then owner.rect.height else owner.rect.width
				owner.layout = {
					kind = if list then "list" else "grid",
					padding = offsetOf(padding, extent),
					direction = direction,
				}
			elseif not isA(child, "UIComponent") then
				visit(child, rootIndex, world, parent, shown, clip, scrollClip, opacity)
			end
		end
	end

	for _, root in roots do
		local world, idx, enabled, ignore =
			not isA(root, "ScreenGui"), #dumpRoots + 1, read(root, "Enabled") ~= false, read(root, "IgnoreGuiInset")
		local opacity, ancestor: unknown = 1, root
		while ancestor ~= nil do
			if isA(ancestor, "CanvasGroup") then
				opacity *= 1 - clamp01(styled(ancestor, "GroupTransparency"), 0)
			end
			ancestor = read(ancestor, "Parent")
		end
		dumpRoots[idx] = {
			opacity = opacity,
			index = idx,
			class = textOf(read(root, "ClassName")) or "LayerCollector",
			path = fullName(root),
			enabled = enabled,
			displayOrder = numberOf(read(root, "DisplayOrder"), 0),
			world = world,
			zIndexBehavior = enumName(read(root, "ZIndexBehavior")),
			screenInsets = enumName(read(root, "ScreenInsets")),
			ignoreGuiInset = if type(ignore) == "boolean" then ignore else nil,
			rect = rectOf(root, world),
		}
		instances += 1
		visit(root, idx, world, nil, enabled, nil, nil, opacity)
	end

	for _, entry in pending do
		for _, dir in DIRECTIONS do
			local target = read(entry.instance, "NextSelection" .. dir)
			if target ~= nil then
				table.insert(
					entry.element.next,
					{ direction = string.lower(dir), index = indexOf[target], path = fullName(target) }
				)
			end
		end
	end

	local failures: { Audit.Failure }? = nil
	if given.failureAttributes ~= nil then
		local list: { Audit.Failure }, scanned: { unknown } = {}, {}
		for _, root in if #given.failureAttributes > 0 then roots else {} do
			table.insert(scanned, root)
			for _, descendant in children(root, "GetDescendants") do
				table.insert(scanned, descendant)
			end
		end
		for _, name in given.failureAttributes do
			for _, instance in scanned do
				local ok, value = call(instance, "GetAttribute", name)
				if ok and value ~= nil then
					table.insert(list, { path = fullName(instance), attribute = name, message = tostring(value) })
				end
			end
		end
		failures = list
	end
	local selectedObject = read(guiService, "SelectedObject")
	return {
		schemaVersion = Audit.SCHEMA_VERSION,
		screen = {
			width = width,
			height = height,
			scale = given.scale or 1,
			guiInset = { left = insetLeft, top = insetTop, right = insetRight, bottom = insetBottom },
			safeArea = areaOf(given.safeArea, given.safeAreaRoot),
			topbarSafeArea = areaOf(given.topbarSafeArea, given.topbarSafeAreaRoot),
			input = given.input or {},
			device = given.device,
		},
		roots = dumpRoots,
		elements = elements,
		selected = if selectedObject ~= nil then indexOf[selectedObject] else nil,
		instances = instances,
		truncated = truncated,
		failures = failures,
	}
end

return { collect = collect }
