--!strict
local Test, Brief, Client = require "../harness", require "../brief", require "../client-probe"
local Bdd = require "../../src/bdd"
local Evidence = require "../../src/evidence"
local Lute, Roblox = require "../../src/lute", require "../../src/roblox"
local Audit, EnvM, Layout, UI =
	require "../../src/roblox/ui-audit",
	require "../../src/roblox/environment",
	require "../../src/roblox/ui-layout",
	require "../../src/roblox/ui-fakes"
local PlaceRuntime = require "../../src/roblox/place-runtime"
local constant, expect = Brief.constant, Test.expect
local T = Roblox.datatypes
local O, S, U2, U, V, C3, TI, E =
	T.UDim2.fromOffset, T.UDim2.fromScale, T.UDim2.new, T.UDim.new, T.Vector2.new, T.Color3.new, T.TweenInfo.new, T.Enum

export type Obj = { [string]: unknown }
export type Fake = { [string]: unknown, Parent: Fake? }
export type Env = EnvM.Environment
export type Inst = EnvM.Instance
export type Own = Bdd.Own
export type LayoutExtra = {
	roots: { Inst }?,
	origin: (() -> { X: number, Y: number })?,
	read: ((Inst, string) -> unknown)?,
	ignoreDecorativeWorldGui: boolean?,
}

local WHITE: Audit.Color, BLACK: Audit.Color = { r = 1, g = 1, b = 1 }, { r = 0, g = 0, b = 0 }
local EMPTY_TEXT: Obj = { content = "", size = 18, bounds = { width = 0, height = 0 }, color = WHITE }
local HIERARCHY: { [string]: string } = {
	ScreenGui = " ScreenGui LayerCollector GuiBase2d Instance ",
	Frame = " Frame GuiObject GuiBase2d Instance ",
	CanvasGroup = " CanvasGroup GuiObject GuiBase2d Instance ",
	TextLabel = " TextLabel GuiObject GuiBase2d Instance ",
	TextButton = " TextButton GuiButton GuiObject GuiBase2d Instance ",
	ScrollingFrame = " ScrollingFrame GuiObject GuiBase2d Instance ",
	UIPadding = " UIPadding UIComponent Instance ",
	UIListLayout = " UIListLayout UIGridStyleLayout UILayout UIComponent Instance ",
	UIStroke = " UIStroke UIComponent Instance ",
	Folder = " Folder Instance ",
	PlayerGui = " PlayerGui BasePlayerGui Instance ",
}
local UNMEASURED: UI.Options = { measureBounds = false, measureText = false }
local M = {
	T = T,
	O = O,
	S = S,
	U2 = U2,
	U = U,
	V = V,
	C3 = C3,
	TI = TI,
	E = E,
	WHITE = WHITE,
	BLACK = BLACK,
	EMPTY_TEXT = EMPTY_TEXT,
	UNMEASURED = UNMEASURED,
	callSvc = Lute.chunk.load "local s, m = ...; return s[m](s, select(3, ...))",
	vecX = Lute.chunk.load "return (...).X",
}
function M.merge(base: Obj, extra: Obj?): Obj
	if extra ~= nil then
		for k, v in extra do
			base[k] = v
		end
	end
	return base
end
function M.invoke(env: Env, obj: Inst, name: string, ...: unknown): unknown
	return (env.method(obj, name)(obj, ...))
end
function M.setProp(env: Env, rule: Inst, name: string, value: unknown)
	env.method(rule, "SetProperty")(rule, name, value)
end
function M.mk(env: Env, class: string, parent: Inst?, props: Obj?): Inst
	local p: { [unknown]: unknown } = {}
	if props ~= nil then
		for k, v in props do
			p[k] = v
		end
	end
	if parent ~= nil then
		p.Parent = parent
	end
	return env.createInstance(class, p)
end
function M.near(value: unknown, expected: number)
	assert(type(value) == "number")
	expect(math.abs(value - expected) < 0.00001):toBe(true)
end
function M.refuses(object: Roblox.Instance, properties: { string }, message: string)
	for _, prop in properties do
		expect(function()
			return object[prop]
		end):toThrow(message)
	end
end
function M.uiEnv(): Env
	return EnvM.create { classes = UI.classes, validateProperty = UI.validateProperty }
end
function M.styleRig(own: Own)
	local env = EnvM.create { classes = UI.classes }
	local ui = UI.attach(env)
	own(ui.close)
	local root, sheet = env.createInstance "Folder", env.createInstance "StyleSheet"
	local frame, link = M.mk(env, "Frame", root), M.mk(env, "StyleLink", root, { StyleSheet = sheet })
	local base = M.mk(env, "StyleRule", sheet, { Selector = "Frame", Priority = 1 })
	local hot = M.mk(env, "StyleRule", sheet, { Selector = ".Hot", Priority = 2 })
	M.setProp(env, base, "BackgroundTransparency", 0)
	M.setProp(env, hot, "BackgroundTransparency", 1)
	return env, ui, frame, base, hot, sheet, link
end
function M.layoutEnv(): Env
	local big = math.huge
	return EnvM.create {
		undeclaredWrites = true,
		classes = {
			UIScale = { super = "Instance", properties = { Scale = 1 } },
			UISizeConstraint = { super = "Instance", properties = { MinSize = V(0, 0), MaxSize = V(big, big) } },
		},
	}
end
function M.attachLayout(env: Env, root: Inst, extra: LayoutExtra?): Layout.Controller
	local opts: Layout.Options = {
		roots = constant(if extra and extra.roots then extra.roots else { root }),
		viewport = constant { X = 800, Y = 600 },
		origin = if extra then extra.origin else nil,
		read = if extra then extra.read else nil,
		ignoreDecorativeWorldGui = if extra then extra.ignoreDecorativeWorldGui else nil,
	}
	return Layout.attach(env, opts)
end
function M.layoutBridge(own: Own, w: number?, h: number?, extra: Lute.FixtureOptions?)
	local roots: { Roblox.Instance } = {}
	local opts: Lute.FixtureOptions = if extra ~= nil then table.clone(extra) else {}
	opts.layout = Client.layout(roots, w, h)
	local bridge = Lute.fixture.bridge(nil, opts)
	own(bridge.close)
	return bridge, roots
end
function M.mountedScreen(own: Own, w: number?, h: number?)
	local bridge, roots = M.layoutBridge(own, w, h)
	local lib = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local env, layout = bridge.environment, assert(bridge.layout)
	local screen = env.createInstance "ScreenGui"
	table.insert(roots, screen)
	local function add(class: string, parent: Roblox.Instance, props: Obj?): Roblox.Instance
		local obj = env.createInstance(class, { Name = class, Parent = parent })
		if obj:IsA "TextLabel" then
			obj.FontFace, obj.TextSize = lib.Font.new "rbxasset://fonts/families/BuilderSans.json", 14
		end
		if props ~= nil then
			for k, v in props do
				obj[k] = v
			end
		end
		return obj
	end
	return { bridge = bridge, env = env, layout = layout, screen = screen, library = lib, roots = roots, add = add }
end
function M.screenAreaBridge(own: Own, client: (string | PlaceRuntime.Client)?, dynVp: boolean?)
	local roots: { Roblox.Instance }, rt: Roblox.PlaceRuntime? = {}, nil
	local function vp(): { X: number, Y: number }
		local d = assert(rt).device().viewport
		return { X = d[1], Y = d[2] }
	end
	local bridge = Lute.fixture.bridge(nil, {
		layout = {
			roots = constant(roots),
			viewport = if dynVp then vp else constant { X = 800, Y = 600 },
			screenArea = function(screen)
				return assert(rt).screenArea(screen)
			end,
		},
	})
	own(bridge.close)
	local engine = bridge.placeEngine()
	local created = Client.runtime(own, bridge, engine, client or "Layout")
	rt = created
	return bridge, engine, created, Client.mount(roots, created), roots
end
function M.mountProbe(
	own: Own,
	src: string,
	frames: number?,
	client: string?,
	name: string?
): (boolean, { string }, number)
	local bridge, roots = M.layoutBridge(own)
	local engine = bridge.placeEngine()
	local rt = Client.runtime(own, bridge, engine, client or "Text")
	Client.mount(roots, rt)
	local ok, done = pcall(Client.run, own, bridge, rt, name or "probe", frames or 240, { src })
	if not ok then
		return false, { tostring(done) }, #engine.diagnostics
	end
	local msgs: { string } = {}
	for _, f in bridge.environment.scheduler.failures do
		table.insert(msgs, tostring(f))
	end
	return done, msgs, #engine.diagnostics
end
function M.lays(src: string, frames: number?): Test.Body
	return function(own)
		local done, msgs = M.mountProbe(own, src, frames)
		expect(table.concat(msgs, "\n")):toBe ""
		expect(done):toBe(true)
	end
end
function M.fontUrl(family: string): string
	return `rbxasset://fonts/families/{family}.json`
end
function M.textSvc(own: Own, font: string?, size: number?, width: number?)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local lib = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local p = bridge.environment.createInstance("GetTextBoundsParams", {
		Font = lib.Font.new(M.fontUrl(font or "BuilderSans")),
		Size = size or 14,
		Width = width or 0,
	})
	return bridge, lib, p, bridge.placeEngine().service "TextService"
end
function M.rect(x: number, y: number, w: number, h: number): Evidence.DesignRect
	return { x = x, y = y, width = w, height = h }
end
function M.aRect(x: number, y: number, w: number, h: number): Obj
	return { x = x, y = y, width = w, height = h }
end
function M.auditText(content: string, size: number, w: number, color: unknown, extra: Obj?): Obj
	local base: Obj = { content = content, size = size, bounds = { width = w, height = size }, fits = true }
	base.color = color or WHITE
	return M.merge(base, extra)
end
function M.auditBtn(index: number, x: number, y: number, extra: Obj?): Obj
	local base: Obj = { index = index, root = 1, class = "TextButton", path = "Gui.Button" .. index }
	base.rect, base.visible, base.interactive, base.selectable, base.active =
		M.aRect(x, y, 60, 48), true, true, true, true
	base.background, base.text = { color = BLACK, transparency = 0 }, M.auditText("Go", 18, 20)
	base.focus = { selectionImage = "default", autoButtonColor = true }
	return M.merge(base, extra)
end
function M.auditLbl(index: number, extra: Obj?): Obj
	local base: Obj = { index = index, root = 1, class = "TextLabel", path = "Gui.Label" .. index }
	base.rect, base.visible = M.aRect(100, 300, 200, 30), true
	base.background, base.text = { color = BLACK, transparency = 0 }, M.auditText("Coins", 16, 50)
	return M.merge(base, extra)
end
function M.auditBox(index: number, class: string, extra: Obj?): Obj
	local item = M.auditLbl(index, M.merge({ class = class }, extra))
	item.text = nil
	return item
end
function M.auditBackdrop(index: number, extra: Obj?): Obj
	local base: Obj = { rect = M.aRect(0, 0, 800, 400), selectable = false, zIndex = 10, text = EMPTY_TEXT }
	return M.auditBtn(index, 0, 0, M.merge(base, extra))
end
function M.auditDump(elements: { Obj }, screen: Obj?): Audit.Dump
	local r = M.aRect(0, 0, 800, 400)
	local r1: Obj = { index = 1, class = "ScreenGui", path = "Gui", enabled = true, world = false, rect = r }
	local r2: Obj = { index = 2, class = "ScreenGui", path = "Overlay", enabled = true, world = false, rect = r }
	local sc = M.merge({ width = 800, height = 400, scale = 1, input = { "touch", "gamepad" } }, screen)
	return Audit.decode {
		schemaVersion = 1,
		screen = sc,
		roots = { r1, r2 },
		elements = elements,
		instances = #elements + 2,
	}
end
function M.auditAnalyze(elements: { Obj }, screen: Obj?, options: Audit.Options?): Audit.Report
	return Audit.analyze(M.auditDump(elements, screen), options)
end
function M.auditCount(report: Audit.Report, rule: string): number
	local s = report.rules[rule]
	return if s ~= nil then s.count else 0
end
function M.auditPaths(report: Audit.Report, rule: string): { string }
	local out: { string } = {}
	for _, v in report.violations do
		if v.rule == rule then
			table.insert(out, v.path)
		end
	end
	table.sort(out)
	return out
end
function M.auditDirLinks(index: number, path: string?): { Obj }
	local out: { Obj } = {}
	for _, dir in { "up", "down", "left", "right" } do
		local entry: Obj = { direction = dir, index = index, path = path or ("Gui.Node" .. index) }
		table.insert(out, entry)
	end
	return out
end
function M.auditInst(class: string, name: string, props: Fake, children: { Fake }?): Fake
	local obj: Fake, list: { Fake } = { ClassName = class, Name = name }, children or {}
	for k, v in props do
		obj[k] = v
	end
	for _, child in list do
		child.Parent = obj
	end
	obj.IsA = function(_s: Fake, q: string): boolean
		return string.find(HIERARCHY[class], " " .. q .. " ", 1, true) ~= nil
	end
	obj.GetChildren = function(_s: Fake): { Fake }
		return table.clone(list)
	end
	obj.GetFullName = function(self: Fake): string
		local names: { string }, cur: Fake? = {}, self
		while cur ~= nil do
			table.insert(names, 1, Brief.asString(cur.Name))
			cur = cur.Parent
		end
		return table.concat(names, ".")
	end
	obj.FindFirstChildOfClass = function(_s: Fake, q: string): Fake?
		for _, child in list do
			if child.ClassName == q then
				return child
			end
		end
		return nil
	end
	return obj
end
function M.auditGui(x: number, y: number, w: number, h: number, extra: Obj?): Fake
	local v: Fake = { AbsolutePosition = { X = x, Y = y }, AbsoluteSize = { X = w, Y = h }, Visible = true }
	v.BackgroundColor3, v.BackgroundTransparency, v.ZIndex = { R = 0, G = 0, B = 0 }, 0, 1
	if extra ~= nil then
		for k, item in extra do
			v[k] = item
		end
	end
	return v
end
function M.designCodes(findings: { Evidence.DesignFinding }, withSev: boolean?): { string }
	local out: { string } = {}
	for i, f in findings do
		if withSev then
			out[i] = `{f.elementId} {f.code} {f.severity}`
		else
			expect(f.severity):toBe "error"
			out[i] = `{f.elementId} {f.code}`
		end
	end
	return out
end
function M.designProblems(entry: Evidence.DesignEntry): { string }
	local out: { string } = {}
	for i, p in entry.problems do
		out[i] = p.code
	end
	return out
end
return M
