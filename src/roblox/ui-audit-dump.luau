--!strict

export type Rect = { x: number, y: number, width: number, height: number }
export type Color = { r: number, g: number, b: number }
export type Insets = { left: number, top: number, right: number, bottom: number }
export type Screen = {
	width: number,
	height: number,
	scale: number,
	guiInset: Insets,
	safeArea: Rect?,
	topbarSafeArea: Rect?,
	input: { string },
	device: string?,
}
export type Root = {
	opacity: number?,
	index: number,
	class: string,
	path: string,
	enabled: boolean,
	displayOrder: number,
	world: boolean,
	screenInsets: string?,
	ignoreGuiInset: boolean?,
	zIndexBehavior: string?,
	rect: Rect,
}
export type Text = {
	content: string,
	size: number,
	bounds: { width: number, height: number },
	xAlignment: string?,
	yAlignment: string?,
	fits: boolean?,
	scaled: boolean,
	wrapped: boolean,
	truncate: string?,
	font: string?,
	bold: boolean,
	color: Color,
	transparency: number,
}
export type Focus = {
	selectionImage: "default" | "visible" | "hidden",
	autoButtonColor: boolean?,
	hoverImage: boolean,
	pressedImage: boolean,
	stateStyled: boolean,
}
export type Link = { direction: string, index: number?, path: string }
export type Layout = { kind: string, padding: number?, direction: string? }
export type Element = {
	groupTransparency: number?,
	opacity: number?,
	index: number,
	parent: number?,
	root: number,
	class: string,
	path: string,
	rect: Rect,
	rotation: number,
	visible: boolean,
	clip: Rect?,
	scrollClip: Rect?,
	zIndex: number,
	order: number,
	interactive: boolean,
	selectable: boolean,
	active: boolean,
	interactable: boolean,
	guiState: string?,
	next: { Link },
	selectionGroup: boolean,
	stops: { string },
	background: { color: Color, transparency: number },
	image: { transparency: number }?,
	text: Text?,
	focus: Focus?,
	padding: Insets?,
	layout: Layout?,
}
export type Failure = { path: string, attribute: string, message: string }
export type Dump = {
	schemaVersion: number,
	screen: Screen,
	roots: { Root },
	elements: { Element },
	selected: number?,
	instances: number,
	truncated: boolean,
	failures: { Failure }?,
}

local SCHEMA_VERSION = 1
local DIRECTIONS = { "up", "down", "left", "right" }
local DIR_SET: { [string]: boolean } = { up = true, down = true, left = true, right = true }

local function fail(label: string, message: string): never
	error(("ui dump %s %s"):format(label, message), 0)
end
local function present(v: unknown): boolean
	return v ~= nil and type(v) ~= "userdata"
end
local function object(v: unknown, label: string): { [unknown]: unknown }
	if type(v) ~= "table" then
		return fail(label, "must be an object")
	end
	local out: { [unknown]: unknown } = {}
	for k, item in v do
		out[k] = item
	end
	return out
end
local function num(v: unknown, label: string): number
	return if type(v) == "number"
			and v == v
			and math.abs(v) ~= math.huge
		then v
		else fail(label, "must be a finite number")
end
local function str(v: unknown, label: string): string
	return if type(v) == "string" then v else fail(label, "must be a string")
end
local function bool(v: unknown, label: string, def: boolean?): boolean
	if not present(v) and def ~= nil then
		return def
	end
	return if type(v) == "boolean" then v else fail(label, "must be a boolean")
end
local function opt<T>(v: unknown, label: string, parse: (unknown, string) -> T): T?
	return if present(v) then parse(v, label) else nil
end
local function array(v: unknown, label: string): { unknown }
	if not present(v) then
		return {}
	end
	if type(v) ~= "table" then
		return fail(label, "must be an array")
	end
	local items, out, i = object(v, label), {}, 1
	while items[i] ~= nil do
		out[i] = items[i]
		i += 1
	end
	return out
end
local function rect(v: unknown, l: string): Rect
	local r = object(v, l)
	return {
		x = num(r.x, l .. ".x"),
		y = num(r.y, l .. ".y"),
		width = math.max(0, num(r.width, l .. ".width")),
		height = math.max(0, num(r.height, l .. ".height")),
	}
end
local function color(v: unknown, l: string): Color
	local r = object(v, l)
	return {
		r = math.clamp(num(r.r, l .. ".r"), 0, 1),
		g = math.clamp(num(r.g, l .. ".g"), 0, 1),
		b = math.clamp(num(r.b, l .. ".b"), 0, 1),
	}
end
local function insets(v: unknown, l: string): Insets
	local r = object(v, l)
	return {
		left = num(r.left, l .. ".left"),
		top = num(r.top, l .. ".top"),
		right = num(r.right, l .. ".right"),
		bottom = num(r.bottom, l .. ".bottom"),
	}
end

local function fields(v: unknown, prefix: string)
	local raw = object(v, prefix)
	local dot = if prefix == "" then "" else prefix .. "."
	return {
		raw = raw,
		n = function(k: string): number
			return num(raw[k], dot .. k)
		end,
		on = function(k: string): number?
			return opt(raw[k], dot .. k, num)
		end,
		s = function(k: string): string
			return str(raw[k], dot .. k)
		end,
		os = function(k: string): string?
			return opt(raw[k], dot .. k, str)
		end,
		b = function(k: string, def: boolean?): boolean
			return bool(raw[k], dot .. k, def)
		end,
		ob = function(k: string): boolean?
			return if present(raw[k]) then bool(raw[k], dot .. k) else nil
		end,
		r = function(k: string): Rect
			return rect(raw[k], dot .. k)
		end,
		oRect = function(k: string): Rect?
			return opt(raw[k], dot .. k, rect)
		end,
	}
end

local function decode(value: unknown): Dump
	local root = fields(value, "")
	if root.raw.schemaVersion ~= SCHEMA_VERSION then
		fail("schemaVersion", ("must be %d"):format(SCHEMA_VERSION))
	end
	local sr = fields(root.raw.screen, "screen")
	local input: { string } = {}
	for i, item in array(sr.raw.input, "screen.input") do
		input[i] = str(item, ("screen.input[%d]"):format(i))
	end
	local screen: Screen = {
		width = sr.n "width",
		height = sr.n "height",
		scale = sr.on "scale" or 1,
		guiInset = if present(sr.raw.guiInset)
			then insets(sr.raw.guiInset, "screen.guiInset")
			else { left = 0, top = 0, right = 0, bottom = 0 },
		safeArea = sr.oRect "safeArea",
		topbarSafeArea = sr.oRect "topbarSafeArea",
		input = input,
		device = sr.os "device",
	}
	local roots: { Root } = {}
	for i, item in array(root.raw.roots, "roots") do
		local e = fields(item, ("roots[%d]"):format(i))
		roots[i] = {
			opacity = math.clamp(e.on "opacity" or 1, 0, 1),
			index = e.n "index",
			class = e.s "class",
			path = e.s "path",
			enabled = e.b("enabled", true),
			displayOrder = e.on "displayOrder" or 0,
			world = e.b("world", false),
			screenInsets = e.os "screenInsets",
			ignoreGuiInset = e.ob "ignoreGuiInset",
			zIndexBehavior = e.os "zIndexBehavior",
			rect = e.r "rect",
		}
	end
	local elements: { Element } = {}
	for i, item in array(root.raw.elements, "elements") do
		local w = ("elements[%d]"):format(i)
		local e = fields(item, w)
		if e.raw.index ~= i then
			fail(w .. ".index", "must equal its position")
		end
		local links: { Link }, stops: { string } = {}, {}
		for li, link in array(e.raw.next, w .. ".next") do
			local lr = fields(link, ("%s.next[%d]"):format(w, li))
			local dir = lr.s "direction"
			if not DIR_SET[dir] then
				fail(("%s.next[%d].direction"):format(w, li), "must be up, down, left or right")
			end
			links[li] = { direction = dir, index = lr.on "index", path = lr.s "path" }
		end
		for si, stop in array(e.raw.stops, w .. ".stops") do
			stops[si] = str(stop, ("%s.stops[%d]"):format(w, si))
		end
		local bg = fields(e.raw.background, w .. ".background")
		local textValue: Text? = nil
		if present(e.raw.text) then
			local t = fields(e.raw.text, w .. ".text")
			local b = fields(t.raw.bounds, w .. ".text.bounds")
			textValue = {
				content = t.s "content",
				xAlignment = t.os "xAlignment",
				yAlignment = t.os "yAlignment",
				size = t.n "size",
				bounds = { width = b.n "width", height = b.n "height" },
				fits = t.ob "fits",
				scaled = t.b("scaled", false),
				wrapped = t.b("wrapped", false),
				truncate = t.os "truncate",
				font = t.os "font",
				bold = t.b("bold", false),
				color = color(t.raw.color, w .. ".text.color"),
				transparency = math.clamp(t.on "transparency" or 0, 0, 1),
			}
		end
		local focus: Focus? = nil
		if present(e.raw.focus) then
			local f = fields(e.raw.focus, w .. ".focus")
			local img = f.s "selectionImage"
			if img ~= "default" and img ~= "visible" and img ~= "hidden" then
				fail(w .. ".focus.selectionImage", "must be default, visible or hidden")
			end
			focus = {
				selectionImage = if img == "default" then "default" elseif img == "visible" then "visible" else "hidden",
				autoButtonColor = f.ob "autoButtonColor",
				hoverImage = f.b("hoverImage", false),
				pressedImage = f.b("pressedImage", false),
				stateStyled = f.b("stateStyled", false),
			}
		end
		local layout: Layout? = nil
		if present(e.raw.layout) then
			local l = fields(e.raw.layout, w .. ".layout")
			layout = { kind = l.s "kind", padding = l.on "padding", direction = l.os "direction" }
		end
		local imageValue: { transparency: number }? = if present(e.raw.image)
			then { transparency = math.clamp(fields(e.raw.image, w .. ".image").n "transparency", 0, 1) }
			else nil
		local parent = e.on "parent"
		if parent ~= nil and (parent < 1 or parent >= i or parent % 1 ~= 0) then
			fail(w .. ".parent", "must name an earlier element")
		end
		local rIdx, gt = e.n "root", e.on "groupTransparency"
		if gt ~= nil and (e.raw.class ~= "CanvasGroup" or gt < 0 or gt > 1) then
			fail(w .. ".groupTransparency", "must be between zero and one on a CanvasGroup")
		end
		local inherited = if parent ~= nil
			then elements[parent].opacity
			elseif roots[rIdx] ~= nil then roots[rIdx].opacity
			else 1
		local opacity = (inherited or 1) * (1 - (gt or 0))
		local proj = e.on "opacity"
		if proj ~= nil and math.abs(proj - opacity) > 1e-6 then
			fail(w .. ".opacity", "must equal inherited CanvasGroup opacity")
		end
		elements[i] = {
			groupTransparency = gt,
			opacity = opacity,
			index = i,
			parent = parent,
			root = rIdx,
			class = e.s "class",
			path = e.s "path",
			rect = e.r "rect",
			rotation = e.on "rotation" or 0,
			visible = e.b("visible", true),
			clip = e.oRect "clip",
			scrollClip = e.oRect "scrollClip",
			zIndex = e.on "zIndex" or 1,
			order = e.on "order" or i,
			interactive = e.b("interactive", false),
			selectable = e.b("selectable", false),
			active = e.b("active", false),
			interactable = e.b("interactable", true),
			guiState = e.os "guiState",
			next = links,
			selectionGroup = e.b("selectionGroup", false),
			stops = stops,
			background = {
				color = color(bg.raw.color, w .. ".background.color"),
				transparency = math.clamp(bg.n "transparency", 0, 1),
			},
			image = imageValue,
			text = textValue,
			focus = focus,
			padding = opt(e.raw.padding, w .. ".padding", insets),
			layout = layout,
		}
	end
	local failures: { Failure }? = nil
	if present(root.raw.failures) then
		local list: { Failure } = {}
		for i, item in array(root.raw.failures, "failures") do
			local e = fields(item, ("failures[%d]"):format(i))
			list[i] = { path = e.s "path", attribute = e.s "attribute", message = e.s "message" }
		end
		failures = list
	end
	return {
		schemaVersion = SCHEMA_VERSION,
		screen = screen,
		roots = roots,
		elements = elements,
		selected = root.on "selected",
		instances = root.on "instances" or #elements,
		truncated = root.b("truncated", false),
		failures = failures,
	}
end

local function intersect(a: Rect?, b: Rect?): Rect?
	if a == nil then
		return b
	end
	if b == nil then
		return a
	end
	local x1, y1 = math.max(a.x, b.x), math.max(a.y, b.y)
	local x2, y2 = math.min(a.x + a.width, b.x + b.width), math.min(a.y + a.height, b.y + b.height)
	return { x = x1, y = y1, width = math.max(0, x2 - x1), height = math.max(0, y2 - y1) }
end

return { SCHEMA_VERSION = SCHEMA_VERSION, DIRECTIONS = DIRECTIONS, decode = decode, intersect = intersect }
