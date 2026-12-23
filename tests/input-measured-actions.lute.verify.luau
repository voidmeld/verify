--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Environment = require "../src/roblox/environment"
local Values = require "../src/roblox/ui-values"

type Instance = Roblox.Instance
type Point = { X: number, Y: number }
type Log = { string }
type Options = { touch: boolean?, controller: boolean? }

local ORDER = { "Button", "ActiveFrame", "Frame", "Label", "Box", "ScrollerEmpty", "Inner", "World" }

local function world(own: (() -> ()) -> (), options: Options?)
	local roots: { Instance } = {}
	local placed: Roblox.PlaceRuntime? = nil
	local bridge = Lute.fixture.bridge(Lute.fixture.load(), {
		handlerErrors = "raise",
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				local v = assert(placed).device().viewport
				return { X = v[1], Y = v[2] }
			end,
			screenArea = function(screen)
				return assert(placed).screenArea(screen)
			end,
		},
	})
	own(function()
		bridge.close()
	end)
	local engine, env = bridge.placeEngine(), bridge.environment
	local runtime = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = {} }, {
		aliases = {},
		cache = Roblox.createPlaceCache(Lute.fixture.host),
		host = Lute.fixture.host,
		client = { name = "Measured", userId = 1, viewport = { x = 800, y = 600 } },
		beforeRender = assert(bridge.layout).step,
	})
	placed = runtime
	own(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	local playerGui = assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui")
	table.insert(roots, playerGui)
	local library = engine.datatypes
	if options and options.touch then
		local sim = engine.service "StudioDeviceSimulatorService"
		env.method(sim, "SetDeviceAsync")(sim, "iphone_14")
	end
	local service, guiService = engine.service "UserInputService", engine.service "GuiService"
	local function inset(): Point
		local v = runtime.device().guiInset
		return { X = v[1], Y = v[2] }
	end
	local input = Roblox.inputHost.simulated(env, {
		playerGui = playerGui,
		inputService = service,
		layout = assert(bridge.layout),
		inset = inset,
		library = library,
		activationWindowSeconds = 0.5,
		read = assert(bridge.ui).styled,
		virtualController = if options then options.controller else nil,
	})
	own(input.close)
	local screen = env.createInstance("ScreenGui", { Parent = playerGui })
	local function step(count: number?)
		for _ = 1, count or 1 do
			runtime.step(1 / 60)
		end
	end
	local function make(class: string, properties: { [unknown]: unknown }): Instance
		if properties.Parent == nil then
			properties.Parent = screen
		end
		return env.createInstance(class, properties)
	end
	local function placedGui(
		class: string,
		x: number,
		y: number,
		w: number,
		h: number,
		extra: { [unknown]: unknown }?
	): Instance
		local props: { [unknown]: unknown } = extra or {}
		props.Position, props.Size = library.UDim2.fromOffset(x, y), library.UDim2.fromOffset(w, h)
		return make(class, props)
	end
	local function action(
		code: string,
		kind: string?,
		context: { [unknown]: unknown }?,
		binding: { [unknown]: unknown }?,
		owner: Instance?
	): (Instance, Log, Instance)
		local parent = owner or env.createInstance("InputContext", context)
		local made = env.createInstance("InputAction", { Type = library.Enum.InputActionType:FromName(kind or "Bool") })
		local props: { [unknown]: unknown } = {}
		for name, value in binding or {} do
			props[name] = value
		end
		props.KeyCode, props.Parent = library.Enum.KeyCode:FromName(code), made
		env.createInstance("InputBinding", props)
		made.Parent, parent.Parent = parent, playerGui
		local log: Log = {}
		for _, name in { "Pressed", "Released" } do
			env.event(made, name):Connect(function()
				table.insert(log, name)
			end)
		end
		return made, log, parent
	end
	local function state(target: Instance): unknown
		local value = env.method(target, "GetState")(target)
		return value
	end
	local function center(object: Instance): Point
		step()
		local at, size = Values.vector(object.AbsolutePosition), Values.vector(object.AbsoluteSize)
		return { X = at.X + size.X / 2, Y = at.Y + size.Y / 2 }
	end
	local function mouseAt(object: Instance): Point
		local at, off = center(object), inset()
		return { X = at.X + off.X, Y = at.Y + off.Y }
	end
	local function minimum(): Point
		local area = env.method(guiService, "GetInsetArea")(guiService, library.Enum.ScreenInsets.None)
		return Values.vector(Environment.read(area, "Min"))
	end
	local function touchAt(object: Instance): Point
		local at, origin = center(object), minimum()
		return { X = at.X - origin.X, Y = at.Y - origin.Y }
	end
	local virtual = Environment.assertObject(env.method(service, "CreateVirtualInput")(service))
	local function hover(at: Point)
		env.method(virtual, "SendMousePosition")(virtual, library.Vector2.new(at.X, at.Y))
		if not (options and options.touch) then
			step()
		end
	end
	local function wheel(at: Point, amount: number)
		env.method(virtual, "SendPointerAction")(virtual, library.Vector2.new(at.X, at.Y), { Wheel = amount })
	end
	local function ptr(x: number, y: number, down: boolean, button: ("left" | "right")?)
		input.pointer { x = x, y = y, button = button or "left", down = down }
	end
	local function click(at: Point, button: ("left" | "right")?)
		ptr(at.X, at.Y, true, button)
		ptr(at.X, at.Y, false, button)
	end
	local function key(code: string, down: boolean)
		input.key { code = code, down = down }
		step()
	end
	local function tap(code: string)
		key(code, true)
		key(code, false)
	end
	return {
		inset = inset,
		env = env,
		engine = engine,
		library = library,
		service = service,
		guiService = guiService,
		input = input,
		screen = screen,
		step = step,
		make = make,
		placed = placedGui,
		action = action,
		state = state,
		mouseAt = mouseAt,
		touchAt = touchAt,
		minimum = minimum,
		hover = hover,
		wheel = wheel,
		ptr = ptr,
		click = click,
		key = key,
		tap = tap,
	}
end

type World = typeof(world(function() end))

local function controls(w: World): { [string]: Instance }
	local scroller =
		w.placed("ScrollingFrame", 520, 100, 160, 160, { CanvasSize = w.library.UDim2.fromOffset(160, 400) })
	return {
		Button = w.placed("TextButton", 20, 100, 80, 60),
		ActiveFrame = w.placed("Frame", 120, 100, 80, 60, { Active = true }),
		Frame = w.placed("Frame", 220, 100, 80, 60, { Active = false }),
		Label = w.placed("TextLabel", 320, 100, 80, 60, { Active = false }),
		Box = w.placed("TextBox", 420, 100, 80, 60, { ClearTextOnFocus = false, Text = "" }),
		Scroller = scroller,
		Inner = w.make("Frame", { Parent = scroller, Size = w.library.UDim2.fromOffset(60, 40), Active = false }),
	}
end

local function points(w: World, items: { [string]: Instance }, at: (Instance) -> Point): { [string]: Point }
	local result: { [string]: Point } = {}
	for name, object in items do
		if name ~= "Scroller" then
			result[name] = at(object)
		end
	end
	local corner = at(items.Scroller)
	result.ScrollerEmpty = { X = corner.X + 50, Y = corner.Y + 50 }
	result.World = { X = 400, Y = 450 }
	return result
end

local function composite(w: World): Instance
	local c = w.library.Enum.KeyCode
	return (w.action("Unknown", "Direction2D", nil, { Up = c.W, Down = c.S, Left = c.A, Right = c.D }))
end

it("delivers keys without scanning, tracks MousePosition and shares the MouseButton1 InputObject", function(own)
	local w = world(own)
	local _, events = w.action "E"
	local game = w.engine.game
	local descendants, scans = game.GetDescendants, 0
	own(w.env.fakeOn(game, "GetDescendants", function()
		scans += 1
		return descendants(game)
	end))
	w.tap "E"
	expect(events):toEqual { "Pressed", "Released" }
	expect(scans):toBe(0)

	local button = w.placed("TextButton", 100, 100, 100, 50)
	local pointer = w.action("MousePosition", "ViewportPosition")
	w.hover { X = 400, Y = 300 }
	local loc = w.env.method(w.service, "GetMouseLocation")(w.service)
	assert(loc == w.library.Vector2.new(400, 300) and w.state(pointer) == loc)
	local start = w.mouseAt(button)
	w.ptr(start.X, start.Y, true)
	expect(w.state(pointer)):toEqual(w.library.Vector2.new(start.X, start.Y))
	w.hover { X = 500, Y = 420 }
	expect(w.state(pointer)):toEqual(w.library.Vector2.new(500, 420))
	w.ptr(500, 420, false)

	local objects: { Instance } = {}
	w.env.event(w.service, "InputBegan"):Connect(function(value)
		local obj = Environment.assertInstance(value)
		if obj.UserInputType == w.library.Enum.UserInputType.MouseButton1 then
			table.insert(objects, obj)
		end
	end)
	w.click { X = 300, Y = 400 }
	expect(objects[1].UserInputState):toBe(w.library.Enum.UserInputState.End)
	w.ptr(320, 410, true)
	assert(rawequal(objects[1], objects[2]) and objects[1].UserInputState == w.library.Enum.UserInputState.Begin)
	w.ptr(500, 300, false)
	local off = w.inset()
	assert(objects[1].UserInputState == w.library.Enum.UserInputState.End)
	expect(objects[1].Position):toEqual(w.library.Vector3.new(500 - off.X, 300 - off.Y, 0))
end)

it("routes left/right mouse buttons and preserves origin decision on cross-target release", function(own)
	local w = world(own)
	local items = controls(w)
	local _, left = w.action "MouseLeftButton"
	local _, right = w.action "MouseRightButton"
	local at = points(w, items, w.mouseAt)
	local reached: { string } = {}
	for _, name in ORDER do
		local before = #left
		w.click(at[name], "left")
		if #left == before + 2 then
			table.insert(reached, name)
		else
			expect(#left):toBe(before)
		end
	end
	expect(reached):toEqual { "Frame", "Label", "ScrollerEmpty", "Inner", "World" }

	local second, log: Log, processed: { boolean } = w.library.Enum.UserInputType.MouseButton2, {}, {}
	for _, name in
		{ "MouseButton2Down", "MouseButton2Click", "MouseButton2Up", "InputBegan", "InputEnded", "Activated" }
	do
		w.env.event(items.Button, name):Connect(function(value)
			if
				(name == "InputBegan" or name == "InputEnded")
				and Environment.assertInstance(value).UserInputType ~= second
			then
				return
			end
			table.insert(log, name)
		end)
	end
	for _, name in { "InputBegan", "InputEnded" } do
		w.env.event(w.service, name):Connect(function(value, gameProcessed)
			if Environment.assertInstance(value).UserInputType == second then
				table.insert(processed, gameProcessed == true)
			end
		end)
	end
	w.click(at.Button, "right")
	expect(log):toEqual { "MouseButton2Down", "InputBegan", "MouseButton2Click", "MouseButton2Up", "InputEnded" }
	expect(right):toEqual {}
	w.click(at.World, "right")
	expect(right):toEqual { "Pressed", "Released" }
	expect(processed):toEqual { true, true, false, false }
	for _, name in { "ActiveFrame", "Box", "Frame" } do
		expect(function()
			w.ptr(at[name].X, at[name].Y, true, "right")
		end):toThrow "unsupported_simulated_input"
	end

	local w2 = world(own)
	local btn, activated = w2.placed("TextButton", 100, 100, 100, 50), 0
	w2.env.event(btn, "Activated"):Connect(function()
		activated += 1
	end)
	local _, log2 = w2.action "MouseLeftButton"
	local over = w2.mouseAt(btn)
	w2.ptr(400, 450, true)
	w2.ptr(over.X, over.Y, false)
	assert(activated == 0)
	expect(log2):toEqual { "Pressed", "Released" }
	w2.ptr(over.X, over.Y, true)
	w2.ptr(400, 450, false)
	expect(log2):toEqual { "Pressed", "Released" }
end)

it(
	"ignores inputs held when their context or action becomes enabled across mouse, touch, keyboard and gamepad",
	function(own)
		local w = world(own)
		local mHeld, mLog, mCtx = w.action("MouseLeftButton", "Bool", { Enabled = false })
		w.ptr(400, 450, true)
		mCtx.Enabled = true
		w.ptr(400, 450, false)
		assert(#mLog == 0 and w.state(mHeld) == false)
		w.click { X = 400, Y = 450 }
		expect(mLog):toEqual { "Pressed", "Released" }

		local kHeld, kLog, kCtx = w.action("E", "Bool", { Enabled = false })
		w.key("E", true)
		kCtx.Enabled = true
		w.step()
		assert(w.state(kHeld) == false)
		w.key("E", false)
		expect(kLog):toEqual {}
		w.tap "E"
		expect(kLog):toEqual { "Pressed", "Released" }
		w.key("E", true)
		kCtx.Enabled = false
		expect(kLog):toEqual { "Pressed", "Released", "Pressed", "Released" }
		w.key("E", false)
		kCtx.Enabled, kHeld.Enabled = true, false
		w.key("E", true)
		kHeld.Enabled = true
		w.key("E", false)
		assert(w.state(kHeld) == false and #kLog == 4)
		w.tap "E"
		expect(#kLog):toBe(6)

		local t = world(own, { touch = true })
		local contact, tLog, tCtx = t.action("TouchPosition", "Bool", { Enabled = false })
		t.ptr(300, 400, true)
		tCtx.Enabled = true
		t.ptr(300, 400, false)
		assert(#tLog == 0 and t.state(contact) == false)
		t.click { X = 300, Y = 400 }
		expect(tLog):toEqual { "Pressed", "Released" }

		local g = world(own, { controller = true })
		local _, gLog, gCtx = g.action("ButtonX", "Bool", { Enabled = false })
		g.key("Eight", true)
		gCtx.Enabled = true
		g.key("Eight", false)
		expect(gLog):toEqual {}
		g.tap "Eight"
		expect(gLog):toEqual { "Pressed", "Released" }
	end
)

it("routes MouseWheel to Direction1D actions as per-frame rate and sets gameProcessed on Active GUI", function(own)
	local w = world(own)
	local items = controls(w)
	local zoom = w.action("MouseWheel", "Direction1D")
	local flag, flagLog = w.action "MouseWheel"
	local processed: { boolean } = {}
	w.env.event(w.service, "InputChanged"):Connect(function(value, gameProcessed)
		if Environment.assertInstance(value).UserInputType == w.library.Enum.UserInputType.MouseWheel then
			table.insert(processed, gameProcessed == true)
		end
	end)
	w.wheel({ X = 400, Y = 450 }, 1)
	expect(w.state(zoom)):toBe(0)
	w.step()
	assert(math.abs(Values.number(w.state(zoom)) / 60 - 1) < 1e-9)
	w.step()
	expect(w.state(zoom)):toBe(0)

	local scroller = w.mouseAt(items.Scroller)
	for _, pt in { w.mouseAt(items.Button), { X = scroller.X + 50, Y = scroller.Y + 50 }, w.mouseAt(items.ActiveFrame) } do
		w.wheel(pt, 1)
		w.step()
		expect(w.state(zoom)):toBe(0)
	end
	for _, name in { "Frame", "Label" } do
		w.wheel(w.mouseAt(items[name]), -1)
		w.step()
		assert(math.abs(Values.number(w.state(zoom)) / 60 + 1) < 1e-9)
		w.step()
		expect(w.state(zoom)):toBe(0)
	end
	assert(#flagLog == 0 and w.state(flag) == false)
	expect({ processed[1], processed[5], processed[4] }):toEqual { false, false, true }
end)

it("gates Escape and Tab by CoreGui, respects priority/sink/modifiers and handles Tab release", function(own)
	local w = world(own)
	local _, escape = w.action "Escape"
	local _, tab = w.action "Tab"
	local began = 0
	w.env.event(w.service, "InputBegan"):Connect(function()
		began += 1
	end)
	w.tap "Escape"
	w.tap "Tab"
	assert(#escape == 0 and #tab == 0 and began == 2)
	local starter, player = w.engine.service "StarterGui", w.library.Enum.CoreGuiType.PlayerList
	w.env.method(starter, "SetCoreGuiEnabled")(starter, player, false)
	expect(w.env.method(starter, "GetCoreGuiEnabled")(starter, player)):toBe(false)
	w.tap "Tab"
	w.tap "Escape"
	expect(tab):toEqual { "Pressed", "Released" }
	expect(escape):toEqual {}

	w.key("Tab", true)
	w.env.method(starter, "SetCoreGuiEnabled")(starter, player, true)
	w.key("Tab", false)
	expect(tab):toEqual { "Pressed", "Released", "Pressed", "Released" }
	w.tap "Tab"
	expect(tab):toEqual { "Pressed", "Released", "Pressed", "Released" }

	local _, first = w.action("K", "Bool", { Priority = 10 })
	local _, second = w.action("K", "Bool", { Priority = 10, Sink = true })
	local _, lower = w.action("K", "Bool", { Priority = 5 })
	w.tap "K"
	expect(first):toEqual { "Pressed", "Released" }
	expect(second):toEqual { "Pressed", "Released" }
	expect(lower):toEqual {}
	local _, plain, ctx = w.action("J", "Bool", { Priority = 1 })
	local _, modified = w.action("J", "Bool", nil, { PrimaryModifier = w.library.Enum.KeyCode.LeftShift }, ctx)
	w.key("LeftShift", true)
	w.tap "J"
	w.key("LeftShift", false)
	expect(plain):toEqual { "Pressed", "Released" }
	expect(modified):toEqual { "Pressed", "Released" }
	w.tap "J"
	expect(plain):toEqual { "Pressed", "Released", "Pressed", "Released" }
	expect(modified):toEqual { "Pressed", "Released" }
end)

it(
	"blocks new keys while TextBox is focused while releasing earlier holds on plain and composite actions",
	function(own)
		local w = world(own)
		local field = w.placed("TextBox", 100, 100, 200, 40, { ClearTextOnFocus = false })
		local _, held = w.action "E"
		local _, typed = w.action "F"
		local move = composite(w)
		local zero, up = w.library.Vector2.new(0, 0), w.library.Vector2.new(0, 1)
		w.key("E", true)
		w.key("W", true)
		expect(held):toEqual { "Pressed" }
		expect(w.state(move)):toEqual(up)
		w.env.method(field, "CaptureFocus")(field)
		w.step(30)
		expect(w.state(move)):toEqual(up)
		w.tap "F"
		w.key("D", true)
		expect(w.state(move)):toEqual(up)
		w.key("E", false)
		w.key("W", false)
		expect(typed):toEqual {}
		expect(held):toEqual { "Pressed", "Released" }
		expect(w.state(move)):toEqual(zero)
		w.env.method(field, "ReleaseFocus")(field, false)
		w.step()
		w.key("W", true)
		expect(w.state(move)):toEqual(up)
		w.key("W", false)
		w.key("D", false)
		expect(w.state(move)):toEqual(zero)
	end
)

it("consumes keyboard navigation while a control is selected while releasing prior holds", function(own)
	local w = world(own)
	local left = w.placed("TextButton", 100, 100, 100, 50, { Name = "Left", Selectable = true })
	local right = w.placed("TextButton", 300, 100, 100, 50, { Name = "Right", Selectable = true })
	local logs: { [string]: Log } = {}
	for _, code in { "Up", "Down", "Left", "Right", "Return", "Q", "W", "A", "S", "D" } do
		local _, log = w.action(code)
		logs[code] = log
	end
	local move = composite(w)
	w.step()
	w.guiService.SelectedObject = left
	for _, code in { "Up", "Down", "Left", "Right", "Return", "Q" } do
		w.tap(code)
	end
	for _, code in { "Up", "Down", "Left", "Right", "Return", "Q" } do
		expect(logs[code]):toEqual(if code == "Q" then { "Pressed", "Released" } else {})
	end
	w.guiService.SelectedObject = left
	w.tap "D"
	expect(w.guiService.SelectedObject):toBe(right)
	w.tap "A"
	expect(w.guiService.SelectedObject):toBe(left)
	w.tap "W"
	w.tap "S"
	for _, code in { "W", "A", "S", "D" } do
		expect(logs[code]):toEqual {}
	end
	expect(w.state(move)):toEqual(w.library.Vector2.new(0, 0))
	w.guiService.SelectedObject = nil
	w.tap "D"
	expect(logs.D):toEqual { "Pressed", "Released" }

	local w2 = world(own)
	local btn = w2.placed("TextButton", 100, 100, 100, 50)
	local arrow, arrowLog = w2.action "Up"
	local letter, letterLog = w2.action "W"
	local move2 = composite(w2)
	w2.key("Up", true)
	w2.key("W", true)
	w2.guiService.SelectedObject = btn
	w2.step(30)
	assert(w2.state(arrow) == true and w2.state(move2) == w2.library.Vector2.new(0, 1))
	w2.key("Up", false)
	w2.key("W", false)
	expect(arrowLog):toEqual { "Pressed", "Released" }
	expect(letterLog):toEqual { "Pressed", "Released" }
	assert(w2.state(letter) == false and w2.state(move2) == w2.library.Vector2.new(0, 0))
end)

it("routes gamepad navigation, ButtonR2 activation, stick consumption and prior holds", function(own)
	local w = world(own, { controller = true })
	local btn = w.placed("TextButton", 100, 100, 100, 50)
	local activations: { unknown } = {}
	w.env.event(btn, "Activated"):Connect(function(value)
		table.insert(activations, Environment.assertInstance(value).UserInputType)
	end)
	local order =
		{ "ButtonA", "ButtonR2", "DPadDown", "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2" }
	local keys: { [string]: string } = {
		ButtonA = "Nine",
		ButtonR2 = "P",
		DPadDown = "Three",
		ButtonB = "Zero",
		ButtonX = "Eight",
		ButtonY = "Seven",
		ButtonL1 = "R",
		ButtonR1 = "O",
		ButtonL2 = "E",
	}
	local logs: { [string]: Log } = {}
	for _, code in order do
		local _, log = w.action(code)
		logs[code] = log
	end
	w.guiService.SelectedObject = btn
	for _, code in order do
		w.tap(keys[code])
	end
	local arrived: { string } = {}
	for _, code in order do
		if #logs[code] > 0 then
			expect(logs[code]):toEqual { "Pressed", "Released" }
			table.insert(arrived, code)
		end
	end
	expect(arrived):toEqual { "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2" }
	expect(activations):toEqual { w.library.Enum.UserInputType.Gamepad1, w.library.Enum.UserInputType.MouseButton1 }

	local stick = w.action("Thumbstick1", "Direction2D")
	w.key("W", true)
	expect(w.state(stick)):toEqual(w.library.Vector2.new(0, 0))
	w.key("W", false)
	w.guiService.SelectedObject = nil
	w.key("W", true)
	expect(w.state(stick)):toEqual(w.library.Vector2.new(0, 1))
	w.key("W", false)

	local w2 = world(own, { controller = true })
	local b2, act2 = w2.placed("TextButton", 100, 100, 100, 50), 0
	w2.env.event(b2, "Activated"):Connect(function()
		act2 += 1
	end)
	local heldKeys: { [string]: string } = { ButtonA = "Nine", ButtonR2 = "P", DPadDown = "Three" }
	local heldLogs: { [string]: Log } = {}
	for code, k in heldKeys do
		local _, log = w2.action(code)
		heldLogs[code] = log
		w2.key(k, true)
	end
	w2.guiService.SelectedObject = b2
	for code, k in heldKeys do
		expect(heldLogs[code]):toEqual { "Pressed" }
		w2.key(k, false)
		expect(heldLogs[code]):toEqual { "Pressed", "Released" }
	end
	expect(act2):toBe(0)

	local w3 = world(own, { controller = true })
	local first = w3.placed("TextButton", 100, 100, 100, 50, { Name = "First" })
	local second = w3.placed("TextButton", 300, 100, 100, 50, { Name = "Second" })
	local r2Log: Log = {}
	for _, target in { first, second } do
		for _, name in { "InputBegan", "MouseButton1Click", "Activated", "InputEnded" } do
			w3.env.event(target, name):Connect(function(value, count)
				if name == "Activated" then
					table.insert(
						r2Log,
						`{target.Name}.Activated {Environment.assertInstance(value).UserInputType} {count}`
					)
					return
				end
				if
					name ~= "MouseButton1Click"
					and Environment.assertInstance(value).UserInputType
						~= w3.library.Enum.UserInputType.MouseButton1
				then
					return
				end
				table.insert(r2Log, `{target.Name}.{name}`)
			end)
		end
	end
	w3.guiService.SelectedObject = first
	w3.key("P", true)
	expect(r2Log):toEqual { "First.InputBegan" }
	w3.key("P", false)
	expect(r2Log):toEqual {
		"First.InputBegan",
		"First.MouseButton1Click",
		"First.Activated Enum.UserInputType.MouseButton1 0",
		"First.InputEnded",
	}
	table.clear(r2Log)
	w3.key("P", true)
	w3.guiService.SelectedObject = second
	w3.key("P", false)
	expect(r2Log):toEqual { "First.InputBegan", "First.InputEnded" }
end)

it("handles touch pixels, delta, GUI filtering, pinch, movement and InputObject poke signals", function(own)
	local w = world(own, { touch = true })
	local pos = w.action("TouchPosition", "ViewportPosition")
	local contact, contactLog = w.action "TouchPosition"
	local delta = w.action("TouchDelta", "Direction2D")
	local mouse = w.action("MousePosition", "ViewportPosition")
	local _, mouseBtn = w.action "MouseLeftButton"
	local objects: { Instance } = {}
	w.env.event(w.service, "InputBegan"):Connect(function(value)
		table.insert(objects, Environment.assertInstance(value))
	end)
	local origin = w.minimum()
	w.ptr(300, 400, true)
	assert(w.state(pos) == w.library.Vector2.new(300, 400) and w.state(contact) == true)
	expect(objects[1].Position):toEqual(w.library.Vector3.new(300 + origin.X, 400 + origin.Y, 0))
	expect(contactLog):toEqual { "Pressed" }
	w.hover { X = 330, Y = 380 }
	expect(w.state(pos)):toEqual(w.library.Vector2.new(330, 380))
	w.step()
	local rate = Values.vector(w.state(delta))
	assert(math.abs(rate.X - 30 * 60) < 1e-6 and math.abs(rate.Y + 20 * 60) < 1e-6)
	w.step()
	expect(w.state(delta)):toEqual(w.library.Vector2.new(0, 0))
	w.ptr(330, 380, false)
	assert(
		w.state(pos) == w.library.Vector2.new(-1, -1)
			and w.state(mouse) == w.library.Vector2.new(0, 0)
			and #mouseBtn == 0
	)
	expect(contactLog):toEqual { "Pressed", "Released" }

	local w2 = world(own, { touch = true })
	local items = controls(w2)
	local _, gLog = w2.action "TouchPosition"
	local at, reached: { string } = points(w2, items, w2.touchAt), {}
	for _, name in ORDER do
		local before = #gLog
		w2.click(at[name])
		if #gLog == before + 2 then
			table.insert(reached, name)
		else
			expect(#gLog):toBe(before)
		end
	end
	expect(reached):toEqual { "Frame", "Label", "World" }

	local w3 = world(own, { touch = true })
	local p3 = w3.action("TouchPosition", "ViewportPosition")
	local _, pLog = w3.action "TouchPosition"
	local pinch = w3.action("TouchPinch", "Direction1D")
	local started = 0
	w3.env.event(w3.service, "TouchStarted"):Connect(function()
		started += 1
	end)
	w3.ptr(200, 400, true)
	w3.input.secondFinger { x = 300, y = 400, down = true }
	assert(started == 2 and w3.state(p3) == w3.library.Vector2.new(-1, -1))
	expect(pLog):toEqual { "Pressed", "Released" }
	w3.input.secondFinger { x = 330, y = 400, down = true }
	expect(w3.state(p3)):toEqual(w3.library.Vector2.new(-1, -1))
	w3.step()
	assert(math.abs(Values.number(w3.state(pinch)) - 30 * 60) < 1e-6)
	w3.step()
	expect(w3.state(pinch)):toBe(0)
	w3.input.secondFinger { x = 330, y = 400, down = false }
	assert(w3.state(p3) == w3.library.Vector2.new(200, 400))
	expect(pLog):toEqual { "Pressed", "Released", "Pressed" }
	w3.ptr(200, 400, false)
	expect(pLog):toEqual { "Pressed", "Released", "Pressed", "Released" }
	w3.ptr(200, 400, true)
	w3.input.secondFinger { x = 300, y = 400, down = true }
	expect(function()
		w3.ptr(200, 400, false)
	end):toThrow "unsupported_simulated_input"
	w3.input.secondFinger { x = 300, y = 400, down = false }
	w3.ptr(200, 400, false)

	local w4 = world(own, { touch = true })
	local touchObj: Instance?, changes: { string }, left = nil, {}, 0
	w4.env.event(w4.service, "TouchStarted"):Connect(function(value)
		local touch = Environment.assertInstance(value)
		touchObj = touch
		w4.env.event(touch, "Changed"):Connect(function(prop)
			table.insert(changes, tostring(prop))
		end)
	end)
	local frame = w4.placed("Frame", 100, 100, 100, 50)
	w4.env.event(frame, "InputEnded"):Connect(function()
		left += 1
	end)
	local fStart = w4.touchAt(frame)
	w4.ptr(fStart.X, fStart.Y, true)
	w4.hover { X = 400, Y = 450 }
	assert(left == 1 and table.find(changes, "Position") ~= nil)
	table.clear(changes)
	w4.hover { X = 420, Y = 460 }
	assert(table.find(changes, "Position") ~= nil)
	w4.ptr(420, 460, false)
	expect(assert(touchObj).UserInputState):toBe(w4.library.Enum.UserInputState.End)

	local w5 = world(own, { touch = true })
	local b5 = w5.placed("TextButton", 100, 100, 100, 50)
	local f5 = w5.placed("Frame", 300, 100, 100, 50)
	w5.action("TouchPinch", "Direction1D")
	local s5, o5 = w5.touchAt(b5), w5.touchAt(f5)
	w5.ptr(s5.X, s5.Y, true)
	expect(function()
		w5.input.secondFinger { x = 400, y = 450, down = true }
	end):toThrow "unsupported_simulated_input"
	w5.ptr(s5.X, s5.Y, false)
	w5.ptr(200, 450, true)
	expect(function()
		w5.input.secondFinger { x = o5.X, y = o5.Y, down = true }
	end):toThrow "unsupported_simulated_input"
	w5.action("TouchDelta", "Direction2D")
	expect(function()
		w5.input.secondFinger { x = 400, y = 450, down = true }
	end):toThrow "unsupported_simulated_input"
	w5.ptr(200, 450, false)

	local obj = w.env.createEngineInstance "InputObject"
	own(function()
		w.env.releaseObject(obj)
	end)
	local pChanges: { string }, pSignals: { string } = {}, {}
	w.env.event(obj, "Changed"):Connect(function(prop)
		table.insert(pChanges, tostring(prop))
	end)
	for _, prop in { "Position", "UserInputState" } do
		obj:GetPropertyChangedSignal(prop):Connect(function()
			table.insert(pSignals, prop)
		end)
	end
	w.env.poke(obj, "Position", w.library.Vector3.new(4, 5, 0))
	w.env.poke(obj, "UserInputState", w.library.Enum.UserInputState.End)
	expect(pChanges):toEqual { "Position", "UserInputState" }
	expect(pSignals):toEqual { "Position", "UserInputState" }
end)

it("Tab treats a StarterGui without a CoreGui simulation as the PlayerList default", function(own)
	local roots: { Instance } = {}
	local bridge = Lute.fixture.bridge(nil, {
		handlerErrors = "raise",
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 800, Y = 600 }
			end,
		},
	})
	own(function()
		bridge.close()
	end)
	local engine, env = bridge.placeEngine(), bridge.environment
	local library, starter = engine.datatypes, engine.service "StarterGui"
	local playerGui = env.createEngineInstance "PlayerGui"
	playerGui.Parent = env.createInstance("Folder", { Parent = engine.game })
	table.insert(roots, playerGui)
	local input = Roblox.inputHost.simulated(env, {
		playerGui = playerGui,
		inputService = engine.service "UserInputService",
		layout = assert(bridge.layout),
		inset = function()
			return { X = 0, Y = 0 }
		end,
		library = library,
		activationWindowSeconds = 0.5,
	})
	own(input.close)
	local ctx = env.createInstance "InputContext"
	local act = env.createInstance("InputAction", { Parent = ctx })
	env.createInstance("InputBinding", { Parent = act, KeyCode = library.Enum.KeyCode.Tab })
	ctx.Parent = playerGui
	local log: Log, began = {}, 0
	env.event(act, "Pressed"):Connect(function()
		table.insert(log, "Pressed")
	end)
	env.event(engine.service "UserInputService", "InputBegan"):Connect(function()
		began += 1
	end)
	expect(function()
		env.method(starter, "GetCoreGuiEnabled")(starter, library.Enum.CoreGuiType.PlayerList)
	end):toThrow "unsupported_method"
	local function tabStep(down: boolean)
		input.key { code = "Tab", down = down }
		env.step(1 / 60)
	end
	tabStep(true)
	tabStep(false)
	assert(#log == 0 and #env.scheduler.failures == 0 and began == 1)
	own(env.fakeOn(starter, "GetCoreGuiEnabled", function(): boolean
		return false
	end))
	tabStep(true)
	expect(log):toEqual { "Pressed" }
	tabStep(false)
end)

return nil
