--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local Environment = require "../src/roblox/environment"
local Values = require "../src/roblox/ui-values"

type Instance = Roblox.Instance
type Point = { X: number, Y: number }
type Log = { string }
type Options = { touch: boolean?, controller: boolean? }

local function world(own: (() -> ()) -> (), options: Options?)
	local roots: { Instance } = {}
	local placed: Roblox.PlaceRuntime? = nil
	local snapshot = Lute.fixture.load()
	local bridge = Lute.fixture.bridge(snapshot, {
		handlerErrors = "raise",
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				local viewport = assert(placed).device().viewport
				return { X = viewport[1], Y = viewport[2] }
			end,
			screenArea = function(screen)
				return assert(placed).screenArea(screen)
			end,
		},
	})
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	local env = bridge.environment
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
		local simulator = engine.service "StudioDeviceSimulatorService"
		env.method(simulator, "SetDeviceAsync")(simulator, "iphone_14")
	end
	local service = engine.service "UserInputService"
	local input = Roblox.inputHost.simulated(env, {
		playerGui = playerGui,
		inputService = service,
		layout = assert(bridge.layout),
		inset = function()
			local inset = runtime.device().guiInset
			return { X = inset[1], Y = inset[2] }
		end,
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
	local function box(x: number, y: number, width: number, height: number): (unknown, unknown)
		return library.UDim2.fromOffset(x, y), library.UDim2.fromOffset(width, height)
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
		local properties: { [unknown]: unknown } = {}
		for name, value in binding or {} do
			properties[name] = value
		end
		properties.KeyCode = library.Enum.KeyCode:FromName(code)
		properties.Parent = made
		env.createInstance("InputBinding", properties)
		made.Parent = parent
		parent.Parent = playerGui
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
		local at = Values.vector(object.AbsolutePosition)
		local size = Values.vector(object.AbsoluteSize)
		return { X = at.X + size.X / 2, Y = at.Y + size.Y / 2 }
	end
	local function mouseAt(object: Instance): Point
		local at = center(object)
		local inset = runtime.device().guiInset
		return { X = at.X + inset[1], Y = at.Y + inset[2] }
	end
	local guiService = engine.service "GuiService"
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
	local function click(at: Point, button: "left" | "right")
		input.pointer { x = at.X, y = at.Y, button = button, down = true }
		input.pointer { x = at.X, y = at.Y, button = button, down = false }
	end
	local function key(code: string, down: boolean)
		input.key { code = code, down = down }
		step()
	end
	local function tap(code: string)
		key(code, true)
		key(code, false)
	end
	local function inset(): Point
		local value = runtime.device().guiInset
		return { X = value[1], Y = value[2] }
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
		box = box,
		action = action,
		state = state,
		center = center,
		mouseAt = mouseAt,
		touchAt = touchAt,
		minimum = minimum,
		hover = hover,
		wheel = wheel,
		click = click,
		key = key,
		tap = tap,
	}
end

type World = typeof(world(function() end))

local function controls(w: World): { [string]: Instance }
	local function placed(class: string, x: number, y: number, extra: { [unknown]: unknown }?): Instance
		local position, size = w.box(x, y, 80, 60)
		local properties = extra or {}
		properties.Position, properties.Size = position, size
		return w.make(class, properties)
	end
	local scroller = w.make("ScrollingFrame", {
		Position = w.library.UDim2.fromOffset(520, 100),
		Size = w.library.UDim2.fromOffset(160, 160),
		CanvasSize = w.library.UDim2.fromOffset(160, 400),
	})
	return {
		Button = placed("TextButton", 20, 100),
		ActiveFrame = placed("Frame", 120, 100, { Active = true }),
		Frame = placed("Frame", 220, 100, { Active = false }),
		Label = placed("TextLabel", 320, 100, { Active = false }),
		Box = placed("TextBox", 420, 100, { ClearTextOnFocus = false, Text = "" }),
		Scroller = scroller,
		Inner = w.make("Frame", {
			Parent = scroller,
			Size = w.library.UDim2.fromOffset(60, 40),
			Active = false,
		}),
	}
end

local ORDER = { "Button", "ActiveFrame", "Frame", "Label", "Box", "ScrollerEmpty", "Inner", "World" }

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

it("delivers a key to a newly attached binding without scanning the place", function(own)
	local w = world(own)
	local _, events = w.action "E"
	local game = w.engine.game
	local descendants = game.GetDescendants
	local scans = 0
	own(w.env.fakeOn(game, "GetDescendants", function()
		scans += 1
		return descendants(game)
	end))
	w.tap "E"
	expect(events):toEqual { "Pressed", "Released" }
	expect(scans):toBe(0)
end)

it("MousePosition reports hover and button-started drags in GetMouseLocation coordinates", function(own)
	local w = world(own)
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local pointer = w.action("MousePosition", "ViewportPosition")
	w.hover { X = 400, Y = 300 }
	local location = w.env.method(w.service, "GetMouseLocation")(w.service)
	expect(location):toEqual(w.library.Vector2.new(400, 300))
	expect(w.state(pointer)):toEqual(location)
	local start = w.mouseAt(button)
	w.input.pointer { x = start.X, y = start.Y, button = "left", down = true }
	expect(w.state(pointer)):toEqual(w.library.Vector2.new(start.X, start.Y))
	w.hover { X = 500, Y = 420 }
	expect(w.state(pointer)):toEqual(w.library.Vector2.new(500, 420))
	w.input.pointer { x = 500, y = 420, button = "left", down = false }
end)

it("left button actions fire only for presses that begin outside an input-consuming GuiObject", function(own)
	local w = world(own)
	local items = controls(w)
	local _, left = w.action "MouseLeftButton"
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
end)

it(
	"the right button clicks a button without reaching actions, reaches them on the world and raises on other GUI",
	function(own)
		local w = world(own)
		local items = controls(w)
		local _, right = w.action "MouseRightButton"
		local second = w.library.Enum.UserInputType.MouseButton2
		local log: Log = {}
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
		local processed: { boolean } = {}
		for _, name in { "InputBegan", "InputEnded" } do
			w.env.event(w.service, name):Connect(function(value, gameProcessed)
				if Environment.assertInstance(value).UserInputType == second then
					table.insert(processed, gameProcessed == true)
				end
			end)
		end
		local at = points(w, items, w.mouseAt)
		w.click(at.Button, "right")
		expect(log):toEqual { "MouseButton2Down", "InputBegan", "MouseButton2Click", "MouseButton2Up", "InputEnded" }
		expect(right):toEqual {}
		w.click(at.World, "right")
		expect(right):toEqual { "Pressed", "Released" }
		expect(processed):toEqual { true, true, false, false }
		for _, name in { "ActiveFrame", "Box", "Frame" } do
			expect(function()
				w.input.pointer { x = at[name].X, y = at[name].Y, button = "right", down = true }
			end):toThrow "unsupported_simulated_input"
		end
	end
)

it("device actions ignore a mouse press or touch held when their context becomes enabled", function(own)
	local w = world(own)
	local held, log, context = w.action("MouseLeftButton", "Bool", { Enabled = false })
	w.input.pointer { x = 400, y = 450, button = "left", down = true }
	context.Enabled = true
	w.input.pointer { x = 400, y = 450, button = "left", down = false }
	expect(log):toEqual {}
	expect(w.state(held)):toBe(false)
	w.click({ X = 400, Y = 450 }, "left")
	expect(log):toEqual { "Pressed", "Released" }
	local t = world(own, { touch = true })
	local contact, touchLog, touchContext = t.action("TouchPosition", "Bool", { Enabled = false })
	t.input.pointer { x = 300, y = 400, button = "left", down = true }
	touchContext.Enabled = true
	t.input.pointer { x = 300, y = 400, button = "left", down = false }
	expect(touchLog):toEqual {}
	expect(t.state(contact)):toBe(false)
	t.input.pointer { x = 300, y = 400, button = "left", down = true }
	t.input.pointer { x = 300, y = 400, button = "left", down = false }
	expect(touchLog):toEqual { "Pressed", "Released" }
end)

it("a mouse press keeps the origin decision when it is released elsewhere", function(own)
	local w = world(own)
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local activated = 0
	w.env.event(button, "Activated"):Connect(function()
		activated += 1
	end)
	local _, log = w.action "MouseLeftButton"
	local over = w.mouseAt(button)
	w.input.pointer { x = 400, y = 450, button = "left", down = true }
	w.input.pointer { x = over.X, y = over.Y, button = "left", down = false }
	expect(log):toEqual { "Pressed", "Released" }
	expect(activated):toBe(0)
	w.input.pointer { x = over.X, y = over.Y, button = "left", down = true }
	w.input.pointer { x = 400, y = 450, button = "left", down = false }
	expect(log):toEqual { "Pressed", "Released" }
end)

it("the MouseButton1 InputObject is one shared object that returns to Begin", function(own)
	local w = world(own)
	local objects: { Instance } = {}
	w.env.event(w.service, "InputBegan"):Connect(function(value)
		local object = Environment.assertInstance(value)
		if object.UserInputType == w.library.Enum.UserInputType.MouseButton1 then
			table.insert(objects, object)
		end
	end)
	w.click({ X = 300, Y = 400 }, "left")
	expect(objects[1].UserInputState):toBe(w.library.Enum.UserInputState.End)
	w.input.pointer { x = 320, y = 410, button = "left", down = true }
	expect(rawequal(objects[1], objects[2])):toBe(true)
	expect(objects[1].UserInputState):toBe(w.library.Enum.UserInputState.Begin)
	w.input.pointer { x = 500, y = 300, button = "left", down = false }
	local inset = w.inset()
	expect(objects[1].UserInputState):toBe(w.library.Enum.UserInputState.End)
	expect(objects[1].Position):toEqual(w.library.Vector3.new(500 - inset.X, 300 - inset.Y, 0))
end)

it(
	"MouseWheel reaches only Direction1D actions, outside buttons, Active objects and ScrollingFrames, as a per-frame rate",
	function(own)
		local w = world(own)
		local items = controls(w)
		local zoom = w.action("MouseWheel", "Direction1D")
		local flag, flagLog = w.action "MouseWheel"
		w.wheel({ X = 400, Y = 450 }, 1)
		expect(w.state(zoom)):toBe(0)
		w.step()
		expect(math.abs(Values.number(w.state(zoom)) / 60 - 1) < 1e-9):toBe(true)
		w.step()
		expect(w.state(zoom)):toBe(0)
		w.wheel(w.mouseAt(items.Button), 1)
		w.step()
		expect(w.state(zoom)):toBe(0)
		local scroller = w.mouseAt(items.Scroller)
		w.wheel({ X = scroller.X + 50, Y = scroller.Y + 50 }, -1)
		w.step()
		expect(w.state(zoom)):toBe(0)
		w.wheel(w.mouseAt(items.ActiveFrame), 1)
		w.step()
		expect(w.state(zoom)):toBe(0)
		for _, name in { "Frame", "Label" } do
			w.wheel(w.mouseAt(items[name]), -1)
			w.step()
			expect(math.abs(Values.number(w.state(zoom)) / 60 + 1) < 1e-9):toBe(true)
			w.step()
			expect(w.state(zoom)):toBe(0)
		end
		expect(flagLog):toEqual {}
		expect(w.state(flag)):toBe(false)
	end
)

it("the wheel reports game processed over an Active GuiObject and not over the world or a non-Active one", function(own)
	local w = world(own)
	local items = controls(w)
	local processed: { boolean } = {}
	w.env.event(w.service, "InputChanged"):Connect(function(value, gameProcessed)
		if Environment.assertInstance(value).UserInputType == w.library.Enum.UserInputType.MouseWheel then
			table.insert(processed, gameProcessed == true)
		end
	end)
	w.wheel({ X = 400, Y = 450 }, 1)
	w.wheel(w.mouseAt(items.Frame), 1)
	w.wheel(w.mouseAt(items.ActiveFrame), 1)
	expect(processed):toEqual { false, false, true }
end)

it("Escape never reaches an input action and Tab only with the PlayerList disabled", function(own)
	local w = world(own)
	local _, escape = w.action "Escape"
	local _, tab = w.action "Tab"
	local began = 0
	w.env.event(w.service, "InputBegan"):Connect(function()
		began += 1
	end)
	w.tap "Escape"
	w.tap "Tab"
	expect(escape):toEqual {}
	expect(tab):toEqual {}
	expect(began):toBe(2)
	local starter = w.engine.service "StarterGui"
	local player = w.library.Enum.CoreGuiType.PlayerList
	w.env.method(starter, "SetCoreGuiEnabled")(starter, player, false)
	expect(w.env.method(starter, "GetCoreGuiEnabled")(starter, player)):toBe(false)
	w.tap "Tab"
	w.tap "Escape"
	expect(tab):toEqual { "Pressed", "Released" }
	expect(escape):toEqual {}
end)

it("a key held when its context or action becomes enabled stays ignored until the next press", function(own)
	local w = world(own)
	local held, log, context = w.action("E", "Bool", { Enabled = false })
	w.key("E", true)
	context.Enabled = true
	w.step()
	expect(w.state(held)):toBe(false)
	w.key("E", false)
	expect(log):toEqual {}
	w.tap "E"
	expect(log):toEqual { "Pressed", "Released" }
	w.key("E", true)
	context.Enabled = false
	expect(log):toEqual { "Pressed", "Released", "Pressed", "Released" }
	w.key("E", false)
	context.Enabled = true
	held.Enabled = false
	w.key("E", true)
	held.Enabled = true
	w.key("E", false)
	expect(w.state(held)):toBe(false)
	expect(#log):toBe(4)
	w.tap "E"
	expect(#log):toBe(6)
end)

it("a pad button held when its context becomes enabled stays ignored", function(own)
	local w = world(own, { controller = true })
	local _, log, context = w.action("ButtonX", "Bool", { Enabled = false })
	w.key("Eight", true)
	context.Enabled = true
	w.key("Eight", false)
	expect(log):toEqual {}
	w.tap "Eight"
	expect(log):toEqual { "Pressed", "Released" }
end)

it("keys never reach actions while a TextBox is focused, but an earlier hold still releases", function(own)
	local w = world(own)
	local position, size = w.box(100, 100, 200, 40)
	local field = w.make("TextBox", { Position = position, Size = size, ClearTextOnFocus = false })
	local _, held = w.action "E"
	local _, typed = w.action "F"
	w.key("E", true)
	expect(held):toEqual { "Pressed" }
	w.env.method(field, "CaptureFocus")(field)
	w.tap "F"
	w.key("E", false)
	expect(typed):toEqual {}
	expect(held):toEqual { "Pressed", "Released" }
	w.env.method(field, "ReleaseFocus")(field, false)
end)

it("arrows and Return are consumed by native selection while a control is selected", function(own)
	local w = world(own)
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local logs: { [string]: Log } = {}
	for _, code in { "Up", "Down", "Left", "Right", "Return", "Q" } do
		local _, log = w.action(code)
		logs[code] = log
	end
	w.guiService.SelectedObject = button
	for code in logs do
		w.tap(code)
	end
	for code, log in logs do
		expect(log):toEqual(if code == "Q" then { "Pressed", "Released" } else {})
	end
end)

it(
	"with a control selected, native navigation consumes A, R2 and the D-pad and the other pad buttons arrive",
	function(own)
		local w = world(own, { controller = true })
		local position, size = w.box(100, 100, 100, 50)
		local button = w.make("TextButton", { Position = position, Size = size })
		local activations: { unknown } = {}
		w.env.event(button, "Activated"):Connect(function(value)
			table.insert(activations, Environment.assertInstance(value).UserInputType)
		end)
		local keys = {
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
		for code in keys do
			local _, log = w.action(code)
			logs[code] = log
		end
		w.guiService.SelectedObject = button
		for _, code in
			{ "ButtonA", "ButtonR2", "DPadDown", "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2" }
		do
			w.tap(keys[code])
		end
		local arrived: { string } = {}
		for _, code in
			{ "ButtonA", "ButtonR2", "DPadDown", "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2" }
		do
			if #logs[code] > 0 then
				expect(logs[code]):toEqual { "Pressed", "Released" }
				table.insert(arrived, code)
			end
		end
		expect(arrived):toEqual { "ButtonB", "ButtonX", "ButtonY", "ButtonL1", "ButtonR1", "ButtonL2" }
		expect(activations):toEqual {
			w.library.Enum.UserInputType.Gamepad1,
			w.library.Enum.UserInputType.MouseButton1,
		}
	end
)

it(
	"equal priorities all fire, a higher sink blocks lower contexts and modified bindings fire with plain ones",
	function(own)
		local w = world(own)
		local _, first = w.action("K", "Bool", { Priority = 10 })
		local _, second = w.action("K", "Bool", { Priority = 10, Sink = true })
		local _, lower = w.action("K", "Bool", { Priority = 5 })
		w.tap "K"
		expect(first):toEqual { "Pressed", "Released" }
		expect(second):toEqual { "Pressed", "Released" }
		expect(lower):toEqual {}
		local _, plain, context = w.action("J", "Bool", { Priority = 1 })
		local _, modified = w.action("J", "Bool", nil, { PrimaryModifier = w.library.Enum.KeyCode.LeftShift }, context)
		w.key("LeftShift", true)
		w.tap "J"
		w.key("LeftShift", false)
		expect(plain):toEqual { "Pressed", "Released" }
		expect(modified):toEqual { "Pressed", "Released" }
		w.tap "J"
		expect(plain):toEqual { "Pressed", "Released", "Pressed", "Released" }
		expect(modified):toEqual { "Pressed", "Released" }
	end
)

it("a touch reports full-device pixels, a rate for TouchDelta and (-1, -1) on lift", function(own)
	local w = world(own, { touch = true })
	local position = w.action("TouchPosition", "ViewportPosition")
	local contact, contactLog = w.action "TouchPosition"
	local delta = w.action("TouchDelta", "Direction2D")
	local mouse = w.action("MousePosition", "ViewportPosition")
	local _, mouseButton = w.action "MouseLeftButton"
	local objects: { Instance } = {}
	w.env.event(w.service, "InputBegan"):Connect(function(value)
		table.insert(objects, Environment.assertInstance(value))
	end)
	local origin = w.minimum()
	w.input.pointer { x = 300, y = 400, button = "left", down = true }
	expect(w.state(position)):toEqual(w.library.Vector2.new(300, 400))
	expect(objects[1].Position):toEqual(w.library.Vector3.new(300 + origin.X, 400 + origin.Y, 0))
	expect(contactLog):toEqual { "Pressed" }
	expect(w.state(contact)):toBe(true)
	w.hover { X = 330, Y = 380 }
	expect(w.state(position)):toEqual(w.library.Vector2.new(330, 380))
	w.step()
	local rate = Values.vector(w.state(delta))
	expect(math.abs(rate.X - 30 * 60) < 1e-6 and math.abs(rate.Y + 20 * 60) < 1e-6):toBe(true)
	w.step()
	expect(w.state(delta)):toEqual(w.library.Vector2.new(0, 0))
	w.input.pointer { x = 330, y = 380, button = "left", down = false }
	expect(w.state(position)):toEqual(w.library.Vector2.new(-1, -1))
	expect(contactLog):toEqual { "Pressed", "Released" }
	expect(w.state(mouse)):toEqual(w.library.Vector2.new(0, 0))
	expect(mouseButton):toEqual {}
end)

it(
	"a touch that begins on an Active object, a button, a TextBox or inside a ScrollingFrame does not reach actions",
	function(own)
		local w = world(own, { touch = true })
		local items = controls(w)
		local _, log = w.action "TouchPosition"
		local at = points(w, items, w.touchAt)
		local reached: { string } = {}
		for _, name in ORDER do
			local before = #log
			w.input.pointer { x = at[name].X, y = at[name].Y, button = "left", down = true }
			w.input.pointer { x = at[name].X, y = at[name].Y, button = "left", down = false }
			if #log == before + 2 then
				table.insert(reached, name)
			else
				expect(#log):toBe(before)
			end
		end
		expect(reached):toEqual { "Frame", "Label", "World" }
	end
)

it(
	"a second finger drops touch actions, TouchPinch is a rate and the first finger resumes with a fresh press",
	function(own)
		local w = world(own, { touch = true })
		local position = w.action("TouchPosition", "ViewportPosition")
		local _, log = w.action "TouchPosition"
		local pinch = w.action("TouchPinch", "Direction1D")
		local started = 0
		w.env.event(w.service, "TouchStarted"):Connect(function()
			started += 1
		end)
		w.input.pointer { x = 200, y = 400, button = "left", down = true }
		w.input.secondFinger { x = 300, y = 400, down = true }
		expect(started):toBe(2)
		expect(w.state(position)):toEqual(w.library.Vector2.new(-1, -1))
		expect(log):toEqual { "Pressed", "Released" }
		w.input.secondFinger { x = 330, y = 400, down = true }
		expect(w.state(position)):toEqual(w.library.Vector2.new(-1, -1))
		w.step()
		expect(math.abs(Values.number(w.state(pinch)) - 30 * 60) < 1e-6):toBe(true)
		w.step()
		expect(w.state(pinch)):toBe(0)
		w.input.secondFinger { x = 330, y = 400, down = false }
		expect(w.state(position)):toEqual(w.library.Vector2.new(200, 400))
		expect(log):toEqual { "Pressed", "Released", "Pressed" }
		w.input.pointer { x = 200, y = 400, button = "left", down = false }
		expect(log):toEqual { "Pressed", "Released", "Pressed", "Released" }
		w.input.pointer { x = 200, y = 400, button = "left", down = true }
		w.input.secondFinger { x = 300, y = 400, down = true }
		expect(function()
			w.input.pointer { x = 200, y = 400, button = "left", down = false }
		end):toThrow "unsupported_simulated_input"
		w.input.secondFinger { x = 300, y = 400, down = false }
		w.input.pointer { x = 200, y = 400, button = "left", down = false }
	end
)

it("touch InputObjects report Position changes while moving and end at End", function(own)
	local w = world(own, { touch = true })
	local object: Instance? = nil
	local changes: { string } = {}
	w.env.event(w.service, "TouchStarted"):Connect(function(value)
		local touch = Environment.assertInstance(value)
		object = touch
		w.env.event(touch, "Changed"):Connect(function(property)
			table.insert(changes, tostring(property))
		end)
	end)
	local position, size = w.box(100, 100, 100, 50)
	local frame = w.make("Frame", { Position = position, Size = size })
	local left = 0
	w.env.event(frame, "InputEnded"):Connect(function()
		left += 1
	end)
	local start = w.touchAt(frame)
	w.input.pointer { x = start.X, y = start.Y, button = "left", down = true }
	w.hover { X = 400, Y = 450 }
	expect(left):toBe(1)
	expect(table.find(changes, "Position") ~= nil):toBe(true)
	table.clear(changes)
	w.hover { X = 420, Y = 460 }
	expect(table.find(changes, "Position") ~= nil):toBe(true)
	w.input.pointer { x = 420, y = 460, button = "left", down = false }
	expect(assert(object).UserInputState):toBe(w.library.Enum.UserInputState.End)
end)

it("poking an InputObject fires Changed and its property signals", function(own)
	local w = world(own)
	local object = w.env.createEngineInstance "InputObject"
	own(function()
		w.env.releaseObject(object)
	end)
	local changes: { string } = {}
	w.env.event(object, "Changed"):Connect(function(property)
		table.insert(changes, tostring(property))
	end)
	local signals: { string } = {}
	for _, property in { "Position", "UserInputState" } do
		object:GetPropertyChangedSignal(property):Connect(function()
			table.insert(signals, property)
		end)
	end
	w.env.poke(object, "Position", w.library.Vector3.new(4, 5, 0))
	w.env.poke(object, "UserInputState", w.library.Enum.UserInputState.End)
	expect(changes):toEqual { "Position", "UserInputState" }
	expect(signals):toEqual { "Position", "UserInputState" }
end)

local function composite(w: World): Instance
	local codes = w.library.Enum.KeyCode
	local made = w.action("Unknown", "Direction2D", nil, {
		Up = codes.W,
		Down = codes.S,
		Left = codes.A,
		Right = codes.D,
	})
	return made
end

it("keys pressed in a focused TextBox never reach a composite, and an earlier hold stays and releases", function(own)
	local w = world(own)
	local position, size = w.box(100, 100, 200, 40)
	local field = w.make("TextBox", { Position = position, Size = size, ClearTextOnFocus = false })
	local move = composite(w)
	local zero, up = w.library.Vector2.new(0, 0), w.library.Vector2.new(0, 1)
	w.key("W", true)
	expect(w.state(move)):toEqual(up)
	w.env.method(field, "CaptureFocus")(field)
	w.step(30)
	expect(w.state(move)):toEqual(up)
	w.key("D", true)
	expect(w.state(move)):toEqual(up)
	w.key("W", false)
	expect(w.state(move)):toEqual(zero)
	w.env.method(field, "ReleaseFocus")(field, false)
	w.step()
	w.key("W", true)
	expect(w.state(move)):toEqual(up)
	w.key("W", false)
	w.key("D", false)
	expect(w.state(move)):toEqual(zero)
end)

it("keys held before a control is selected stay pressed and release while it is selected", function(own)
	local w = world(own)
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local arrow, arrowLog = w.action "Up"
	local letter, letterLog = w.action "W"
	local move = composite(w)
	w.key("Up", true)
	w.key("W", true)
	w.guiService.SelectedObject = button
	w.step(30)
	expect(w.state(arrow)):toBe(true)
	expect(w.state(move)):toEqual(w.library.Vector2.new(0, 1))
	w.key("Up", false)
	w.key("W", false)
	expect(arrowLog):toEqual { "Pressed", "Released" }
	expect(letterLog):toEqual { "Pressed", "Released" }
	expect(w.state(letter)):toBe(false)
	expect(w.state(move)):toEqual(w.library.Vector2.new(0, 0))
end)

it("pad buttons held before a control is selected stay pressed and release while it is selected", function(own)
	local w = world(own, { controller = true })
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local activated = 0
	w.env.event(button, "Activated"):Connect(function()
		activated += 1
	end)
	local keys: { [string]: string } = { ButtonA = "Nine", ButtonR2 = "P", DPadDown = "Three" }
	local logs: { [string]: Log } = {}
	for code, key in keys do
		local _, log = w.action(code)
		logs[code] = log
		w.key(key, true)
	end
	w.guiService.SelectedObject = button
	for code, key in keys do
		expect(logs[code]):toEqual { "Pressed" }
		w.key(key, false)
		expect(logs[code]):toEqual { "Pressed", "Released" }
	end
	expect(activated):toBe(0)
end)

it("W, A, S and D move a selected control like the arrows and do not reach actions", function(own)
	local w = world(own)
	local first, size = w.box(100, 100, 100, 50)
	local left = w.make("TextButton", { Name = "Left", Position = first, Size = size, Selectable = true })
	local second = w.box(300, 100, 100, 50)
	local right = w.make("TextButton", { Name = "Right", Position = second, Size = size, Selectable = true })
	local logs: { [string]: Log } = {}
	for _, code in { "W", "A", "S", "D" } do
		local _, log = w.action(code)
		logs[code] = log
	end
	local move = composite(w)
	w.step()
	w.guiService.SelectedObject = left
	w.tap "D"
	expect(w.guiService.SelectedObject):toBe(right)
	w.tap "A"
	expect(w.guiService.SelectedObject):toBe(left)
	w.tap "W"
	w.tap "S"
	for _, log in logs do
		expect(log):toEqual {}
	end
	expect(w.state(move)):toEqual(w.library.Vector2.new(0, 0))
	w.guiService.SelectedObject = nil
	w.tap "D"
	expect(logs.D):toEqual { "Pressed", "Released" }
end)

it("ButtonR2 on a selected button clicks it with a MouseButton1 object and click count 0", function(own)
	local w = world(own, { controller = true })
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local log: Log = {}
	for _, name in { "InputBegan", "MouseButton1Click", "Activated", "InputEnded" } do
		w.env.event(button, name):Connect(function(value, count)
			if name == "Activated" then
				local object = Environment.assertInstance(value)
				table.insert(log, `Activated {tostring(object.UserInputType)} {tostring(count)}`)
				return
			end
			if name ~= "MouseButton1Click" then
				local object = Environment.assertInstance(value)
				if object.UserInputType ~= w.library.Enum.UserInputType.MouseButton1 then
					return
				end
			end
			table.insert(log, name)
		end)
	end
	w.guiService.SelectedObject = button
	w.key("P", true)
	expect(log):toEqual { "InputBegan" }
	w.key("P", false)
	expect(log):toEqual { "InputBegan", "MouseButton1Click", "Activated Enum.UserInputType.MouseButton1 0", "InputEnded" }
end)

it("the left stick is consumed while a control is selected", function(own)
	local w = world(own, { controller = true })
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local stick = w.action("Thumbstick1", "Direction2D")
	w.guiService.SelectedObject = button
	w.key("W", true)
	expect(w.state(stick)):toEqual(w.library.Vector2.new(0, 0))
	w.key("W", false)
	w.guiService.SelectedObject = nil
	w.key("W", true)
	expect(w.state(stick)):toEqual(w.library.Vector2.new(0, 1))
	w.key("W", false)
end)

it("a Tab press that reached an action releases after the PlayerList returns", function(own)
	local w = world(own)
	local _, tab = w.action "Tab"
	local starter = w.engine.service "StarterGui"
	local player = w.library.Enum.CoreGuiType.PlayerList
	w.env.method(starter, "SetCoreGuiEnabled")(starter, player, false)
	w.key("Tab", true)
	w.env.method(starter, "SetCoreGuiEnabled")(starter, player, true)
	w.key("Tab", false)
	expect(tab):toEqual { "Pressed", "Released" }
	w.tap "Tab"
	expect(tab):toEqual { "Pressed", "Released" }
end)

it("a second finger raises where touch actions are bound and the touches involve GUI", function(own)
	local w = world(own, { touch = true })
	local position, size = w.box(100, 100, 100, 50)
	local button = w.make("TextButton", { Position = position, Size = size })
	local frame = w.make("Frame", { Position = w.library.UDim2.fromOffset(300, 100), Size = size })
	w.action("TouchPinch", "Direction1D")
	local start = w.touchAt(button)
	w.input.pointer { x = start.X, y = start.Y, button = "left", down = true }
	expect(function()
		w.input.secondFinger { x = 400, y = 450, down = true }
	end):toThrow "unsupported_simulated_input"
	w.input.pointer { x = start.X, y = start.Y, button = "left", down = false }
	w.input.pointer { x = 200, y = 450, button = "left", down = true }
	local over = w.touchAt(frame)
	expect(function()
		w.input.secondFinger { x = over.X, y = over.Y, down = true }
	end):toThrow "unsupported_simulated_input"
	w.action("TouchDelta", "Direction2D")
	expect(function()
		w.input.secondFinger { x = 400, y = 450, down = true }
	end):toThrow "unsupported_simulated_input"
	w.input.pointer { x = 200, y = 450, button = "left", down = false }
end)

it("ButtonR2 ends its MouseButton1 input on the first button when selection moves during the press", function(own)
	local w = world(own, { controller = true })
	local position, size = w.box(100, 100, 100, 50)
	local first = w.make("TextButton", { Name = "First", Position = position, Size = size })
	local other = w.box(300, 100, 100, 50)
	local second = w.make("TextButton", { Name = "Second", Position = other, Size = size })
	local log: Log = {}
	for _, target in { first, second } do
		for _, name in { "InputBegan", "MouseButton1Click", "Activated", "InputEnded" } do
			w.env.event(target, name):Connect(function(value)
				if name == "InputBegan" or name == "InputEnded" then
					local object = Environment.assertInstance(value)
					if object.UserInputType ~= w.library.Enum.UserInputType.MouseButton1 then
						return
					end
				end
				table.insert(log, `{tostring(target.Name)}.{name}`)
			end)
		end
	end
	w.guiService.SelectedObject = first
	w.key("P", true)
	w.guiService.SelectedObject = second
	w.key("P", false)
	expect(log):toEqual { "First.InputBegan", "First.InputEnded" }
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
	local engine = bridge.placeEngine()
	local env = bridge.environment
	local library = engine.datatypes
	local starter = engine.service "StarterGui"
	local holder = env.createInstance("Folder", { Parent = engine.game })
	local playerGui = env.createEngineInstance "PlayerGui"
	playerGui.Parent = holder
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
	local context = env.createInstance "InputContext"
	local action = env.createInstance("InputAction", { Parent = context })
	env.createInstance("InputBinding", { Parent = action, KeyCode = library.Enum.KeyCode.Tab })
	context.Parent = playerGui
	local log: Log = {}
	env.event(action, "Pressed"):Connect(function()
		table.insert(log, "Pressed")
	end)
	local began = 0
	env.event(engine.service "UserInputService", "InputBegan"):Connect(function()
		began += 1
	end)
	expect(function()
		env.method(starter, "GetCoreGuiEnabled")(starter, library.Enum.CoreGuiType.PlayerList)
	end):toThrow "unsupported_method"
	input.key { code = "Tab", down = true }
	env.step(1 / 60)
	input.key { code = "Tab", down = false }
	env.step(1 / 60)
	expect(log):toEqual {}
	expect(env.scheduler.failures):toEqual {}
	expect(began):toBe(1)
	local restore = env.fakeOn(starter, "GetCoreGuiEnabled", function(): boolean
		return false
	end)
	own(restore)
	input.key { code = "Tab", down = true }
	env.step(1 / 60)
	expect(log):toEqual { "Pressed" }
	input.key { code = "Tab", down = false }
	env.step(1 / 60)
end)

return nil
