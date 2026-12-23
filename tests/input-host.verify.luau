--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Input = require "../src/roblox/input-host"
local Environment = require "../src/roblox/environment"
local Layout = require "../src/roblox/ui-layout"
local Datatypes = require "../src/roblox/datatypes"

local function enumItems(pairs: { { unknown } }): { { name: string, value: number } }
	local out: { { name: string, value: number } } = {}
	for _, pair in pairs do
		local name, value = pair[1], pair[2]
		assert(type(name) == "string" and type(value) == "number")
		table.insert(out, { name = name, value = value })
	end
	return out
end

local function pointerFixture(raiseErrors: boolean?)
	local library = Datatypes.create {
		enums = {
			UserInputType = enumItems { { "MouseButton1", 0 }, { "MouseMovement", 4 } },
			UserInputState = enumItems { { "Begin", 0 }, { "Change", 1 }, { "End", 2 }, { "Cancel", 3 } },
			KeyCode = enumItems {
				{ "None", 0 },
				{ "Tab", 9 },
				{ "Thumbstick1", 1016 },
				{ "MouseLeftButton", 1026 },
				{ "MousePosition", 1033 },
				{ "MouseDelta", 1048 },
			},
			InputActionType = enumItems { { "Bool", 0 }, { "Direction2D", 2 } },
			InputBindingType = enumItems { { "Automatic", 0 }, { "Scriptable", 1 } },
			ZIndexBehavior = enumItems { { "Global", 0 }, { "Sibling", 1 } },
		},
	}
	local guiObject = table.clone(Environment.BASIC_CLASSES.GuiObject)
	local properties = table.clone(assert(guiObject.properties))
	properties.Interactable = true
	guiObject.properties = properties
	guiObject.events = { "InputBegan", "InputChanged", "InputEnded", "MouseEnter", "MouseLeave", "MouseMoved" }
	local instance = table.clone(Environment.BASIC_CLASSES.Instance)
	instance.super = "Object"
	local none = library.Enum.KeyCode.None
	local env = Environment.create {
		handlerErrors = if raiseErrors then "raise" else nil,
		undeclaredWrites = true,
		undeclaredReads = "nil",
		classes = {
			Object = { creatable = false },
			Instance = instance,
			GuiObject = guiObject,
			BasePlayerGui = { super = "Instance", creatable = false },
			PlayerGui = { super = "BasePlayerGui", creatable = false },
			GuiButton = {
				super = "GuiObject",
				creatable = false,
				properties = { Active = true },
				events = { "Activated", "MouseButton1Down", "MouseButton1Up", "MouseButton1Click" },
			},
			TextButton = { super = "GuiButton" },
			UserInputService = {
				super = "Instance",
				creatable = false,
				events = { "InputBegan", "InputChanged", "InputEnded" },
			},
			InputObject = {
				super = "Instance",
				creatable = false,
				properties = {
					Position = library.Vector3.new(0, 0, 0),
					Delta = library.Vector3.new(0, 0, 0),
					KeyCode = none,
					UserInputType = library.Enum.UserInputType.MouseMovement,
					UserInputState = library.Enum.UserInputState.Change,
				},
			},
			VirtualInput = { super = "Object", creatable = false },
			InputContext = { super = "Instance", properties = { Enabled = true, Sink = false, Priority = 0 } },
			InputAction = {
				super = "Instance",
				properties = { Enabled = true, Type = library.Enum.InputActionType.Bool },
				events = { "Pressed", "Released", "StateChanged" },
				methods = { Fire = true },
			},
			InputBinding = {
				super = "Instance",
				properties = {
					Type = library.Enum.InputBindingType.Automatic,
					KeyCode = none,
					UIButton = false,
					Up = none,
					Down = none,
					Left = none,
					Right = none,
					Forward = none,
					Backward = none,
				},
			},
		},
	}
	local gui, service = env.createEngineInstance "PlayerGui", env.createEngineInstance "UserInputService"
	local screen =
		env.createInstance("ScreenGui", { Parent = gui, ZIndexBehavior = library.Enum.ZIndexBehavior.Global })
	local base = env.createInstance("TextButton", {
		Name = "Base",
		Parent = screen,
		Position = library.UDim2.fromOffset(180, 120),
		Size = library.UDim2.fromOffset(100, 80),
		ZIndex = 3,
	})
	local child = env.createInstance("Frame", {
		Name = "Child",
		Parent = base,
		Position = library.UDim2.fromOffset(10, 10),
		Size = library.UDim2.fromOffset(40, 40),
		ZIndex = 4,
	})
	local overlay = env.createInstance("Frame", {
		Name = "Overlay",
		Parent = screen,
		Position = library.UDim2.fromOffset(180, 120),
		Size = library.UDim2.fromOffset(100, 80),
		ZIndex = 5,
		BackgroundTransparency = 1,
	})
	local layout = Layout.attach(env, {
		roots = function()
			return { gui }
		end,
		viewport = function()
			return { X = 800, Y = 600 }
		end,
		origin = function()
			return { X = 0, Y = -58 }
		end,
	})
	local backend = Input.simulated(env, {
		playerGui = gui,
		inputService = service,
		layout = layout,
		inset = function()
			return { X = 0, Y = 58 }
		end,
		library = library,
		activationWindowSeconds = 0.5,
	})
	local function ptr(x: number, y: number, down: boolean)
		backend.pointer { x = x, y = y, button = "left", down = down }
	end
	local function click(x: number?, y: number?, hold: number?)
		local px, py = x or 200, y or 140
		ptr(px, py, true)
		if hold then
			env.step(hold)
		end
		ptr(px, py, false)
	end
	local function virtual()
		local device = Environment.assertObject(env.method(service, "CreateVirtualInput")(service))
		return device, env.method(device, "SendMousePosition"), env.method(device, "SendMouseButton")
	end
	local function cleanup()
		backend.close()
		gui:Destroy()
		service:Destroy()
	end
	return {
		env = env,
		library = library,
		gui = gui,
		service = service,
		screen = screen,
		base = base,
		child = child,
		overlay = overlay,
		backend = backend,
		ptr = ptr,
		click = click,
		virtual = virtual,
		cleanup = cleanup,
	}
end

local function owned(own: (() -> ()) -> (), raiseErrors: boolean?)
	local f = pointerFixture(raiseErrors)
	own(f.cleanup)
	return f
end

local function counter(env: Environment.Environment, target: Environment.Instance, event: string): () -> number
	local n = 0
	env.event(target, event):Connect(function()
		n += 1
	end)
	return function(): number
		return n
	end
end

describe("semantic input adapter", function()
	it("idle frames need no pointer geometry before movement", function(own)
		local f, queried = owned(own), 0
		local backend = Input.simulated(f.env, {
			playerGui = f.gui,
			inputService = f.service,
			layout = {
				step = function() end,
				flush = function() end,
				objectsAtPosition = function()
					queried += 1
					return {}
				end,
				close = function() end,
			},
			inset = function()
				return { X = 0, Y = 0 }
			end,
			library = f.library,
			activationWindowSeconds = 0.5,
		})
		own(backend.close)
		f.env.step(1 / 60)
		expect(queried):toEqual(0)
	end)

	it("native nonmatching Tab and Thumbstick contexts preserve pointer routing", function(own)
		local f = owned(own, true)
		local tab = f.env.createInstance("InputContext", { Parent = f.gui, Priority = 1500 })
		local thumb = f.env.createInstance("InputContext", { Parent = f.gui, Priority = 30 })
		local changes, clicks = 0, counter(f.env, f.base, "Activated")
		for _, entry in
			{
				{ context = tab, key = "Tab", kind = "Bool" },
				{ context = thumb, key = "Thumbstick1", kind = "Direction2D" },
			}
		do
			local action = f.env.createInstance(
				"InputAction",
				{ Parent = entry.context, Type = f.library.Enum.InputActionType[entry.kind] }
			)
			f.env.createInstance("InputBinding", { Parent = action, KeyCode = f.library.Enum.KeyCode[entry.key] })
			for _, name in { "Pressed", "Released", "StateChanged" } do
				f.env.event(action, name):Connect(function()
					changes += 1
				end)
			end
		end
		for _, tabEnabled in { false, true } do
			for _, thumbEnabled in { false, true } do
				for _, sink in { false, true } do
					tab.Enabled, thumb.Enabled, tab.Sink, thumb.Sink = tabEnabled, thumbEnabled, sink, sink
					f.env.step(0.01)
					f.click()
				end
			end
		end
		assert(changes == 0 and clicks() == 8)
		expect(f.env.errors):toEqual {}
	end)

	it("unmeasured automatic mouse movement bindings still refuse input before dispatch", function(own)
		local f = owned(own, true)
		local context = f.env.createInstance("InputContext", { Parent = f.gui })
		local action = f.env.createInstance("InputAction", { Parent = context })
		f.env.createInstance("InputBinding", { Parent = action, KeyCode = f.library.Enum.KeyCode.MouseDelta })
		local events = counter(f.env, f.service, "InputBegan")
		assert(not pcall(f.ptr, 200, 140, true) and events() == 0)
	end)

	it("UIButton and MouseLeftButton bindings drive Bool actions under native gating rules", function(own)
		local f1 = owned(own, true)
		local ctx1 = f1.env.createInstance("InputContext", { Parent = f1.gui })
		local act1 = f1.env.createInstance("InputAction", { Parent = ctx1 })
		f1.env.createInstance("InputBinding", { Parent = act1, UIButton = f1.base })
		local fired1: { boolean } = {}
		f1.env.fake("InputAction.Fire", function(_target: unknown, value: boolean)
			table.insert(fired1, value)
		end)
		f1.click(200, 140, 0.01)
		f1.env.step(0.01)
		expect(fired1):toEqual { true, false }
		act1.Enabled = false
		f1.click()
		expect(#fired1):toBe(2)

		local f = owned(own, true)
		local context = f.env.createInstance("InputContext", { Parent = f.gui })
		local action = f.env.createInstance("InputAction", { Parent = context })
		local binding =
			f.env.createInstance("InputBinding", { Parent = action, KeyCode = f.library.Enum.KeyCode.MouseLeftButton })
		local fired: { boolean } = {}
		f.env.fake("InputAction.Fire", function(_target: unknown, value: boolean)
			table.insert(fired, value)
		end)
		f.ptr(200, 140, true)
		f.ptr(600, 400, false)
		expect(fired):toEqual {}
		f.ptr(600, 400, true)
		f.ptr(200, 140, false)
		expect(fired):toEqual { true, false }
		for _, inactive in { "context", "action", "scriptable" } do
			context.Enabled = inactive ~= "context"
			action.Enabled = inactive ~= "action"
			binding.Type = if inactive == "scriptable"
				then f.library.Enum.InputBindingType.Scriptable
				else f.library.Enum.InputBindingType.Automatic
			f.click(600, 400)
		end
		expect(fired):toEqual { true, false }
		expect(f.env.errors):toEqual {}
	end)

	it(
		"VirtualInput clicks without a preceding move, accepts omitted/explicit counts, and keeps window counting",
		function(own)
			local f = owned(own)
			local activations = counter(f.env, f.base, "Activated")
			local virtual, _, send = f.virtual()
			local at, button = f.library.Vector2.new(200, 140), f.library.Enum.UserInputType.MouseButton1
			send(virtual, at, button, true, 0)
			send(virtual, at, button, false, 0)
			expect(activations()):toBe(0)
			f.env.step(1 / 60)
			assert(activations() == 1 and #f.env.errors == 0)

			local f2 = owned(own)
			local counts: { number } = {}
			f2.env.event(f2.base, "Activated"):Connect(function(_input, count)
				assert(type(count) == "number")
				table.insert(counts, count)
			end)
			local v2, move2, send2 = f2.virtual()
			local at2, btn2 = f2.library.Vector2.new(200, 140), f2.library.Enum.UserInputType.MouseButton1
			move2(v2, at2)
			send2(v2, at2, btn2, true)
			send2(v2, at2, btn2, false)
			f2.env.step(1 / 60)
			f2.env.step(0.6)
			for count = 0, 1 do
				send2(v2, at2, btn2, true, count)
				send2(v2, at2, btn2, false, count)
				f2.env.step(0.02)
			end
			f2.env.step(0.6)
			send2(v2, at2, btn2, true, 1)
			send2(v2, at2, btn2, false, 1)
			f2.env.step(1 / 60)
			expect(counts):toEqual { 0, 0, 1, 0 }
		end
	)

	it("captured release timing counts repeated activation per target and resets after a long hold", function(own)
		local f = owned(own)
		local other = assert(f.base:Clone())
		other.Name, other.Position, other.Parent = "Other", f.library.UDim2.fromOffset(450, 120), f.screen
		local counts: { string } = {}
		for _, target in { f.base, other } do
			f.env.event(target, "Activated"):Connect(function(_input, count)
				assert(type(count) == "number")
				table.insert(counts, tostring(target.Name) .. ":" .. count)
			end)
		end
		f.click(200)
		f.env.step(0.1)
		f.click(200)
		f.env.step(0.1)
		f.click(470)
		f.env.step(0.1)
		f.click(200)
		f.env.step(0.6)
		f.click(200)
		f.click(200, 140, 0.8)
		f.click(200)
		expect(counts):toEqual { "Base:0", "Base:1", "Other:0", "Base:2", "Base:0", "Base:0", "Base:1" }
	end)

	it("virtual input and typed pointer operations share the same press state", function(own)
		local f = owned(own)
		local virtual, move, send = f.virtual()
		local another, _, anotherSend = f.virtual()
		assert(
			virtual:IsA "VirtualInput"
				and not virtual:IsA "Instance"
				and another ~= virtual
				and not Environment.isInstance(virtual)
				and f.env.propertyOf(virtual, "Destroy") == nil
				and f.env.propertyOf(virtual, "Parent") == nil
		)
		local at, btn = f.library.Vector2.new(200, 140), f.library.Enum.UserInputType.MouseButton1
		local pressedButtons = f.env.method(f.service, "GetMouseButtonsPressed")
		local function pressedCount(): number
			local list = pressedButtons(f.service)
			assert(type(list) == "table")
			return #list
		end
		move(virtual, at)
		expect(pressedCount()):toEqual(0)
		send(virtual, at, btn, true, 0)
		assert(not pcall(send, virtual, at, btn, true, 0))
		f.env.step(1 / 60)
		local heldValue = pressedButtons(f.service)
		assert(type(heldValue) == "table")
		local held: { Environment.Instance } = {}
		for _, value in heldValue do
			table.insert(held, Environment.assertInstance(value))
		end
		assert(#held == 1 and held[1].UserInputType == btn)
		assert(not pcall(anotherSend, another, at, btn, true, 0) and not pcall(f.ptr, 200, 140, true))
		f.ptr(200, 140, false)
		assert(pressedCount() == 0 and not pcall(send, virtual, at, btn, false, 0))
	end)

	it("stationary scene changes invalidate hover silently until explicit movement", function(own)
		local f = owned(own)
		local virtual, move = f.virtual()
		local at = f.library.Vector2.new(200, 140)
		move(virtual, at)
		f.env.step(1 / 60)
		local leaves, enters, inputChanged =
			counter(f.env, f.base, "MouseLeave"),
			counter(f.env, f.base, "MouseEnter"),
			counter(f.env, f.service, "InputChanged")
		f.base.Visible = false
		f.env.step(1 / 60)
		f.base.Visible = true
		f.env.step(1 / 60)
		assert(leaves() == 0 and enters() == 0 and inputChanged() == 0)
		move(virtual, at)
		f.env.step(1 / 60)
		assert(enters() == 1 and inputChanged() == 1)
		move(virtual, at)
		f.env.step(1 / 60)
		assert(enters() == 1 and inputChanged() == 2)
	end)

	it("button input displacement follows button events while virtual movement Delta stays zero", function(own)
		local f = owned(own)
		local device, move, send = f.virtual()
		local deltas: { unknown }, began: Environment.Instance? = {}, nil
		for _, name in { "InputBegan", "InputChanged", "InputEnded" } do
			f.env.event(f.service, name):Connect(function(value)
				local object = Environment.assertInstance(value)
				table.insert(deltas, object.Delta)
				if name == "InputBegan" and began == nil then
					began = object
				end
			end)
		end
		local btn, v2, v3 = f.library.Enum.UserInputType.MouseButton1, f.library.Vector2.new, f.library.Vector3.new
		local steps: { { p: unknown, down: boolean? } } = {
			{ p = v2(200, 140) },
			{ p = v2(200, 140), down = true },
			{ p = v2(210, 150) },
			{ p = v2(210, 150), down = false },
			{ p = v2(230, 170) },
			{ p = v2(230, 170), down = true },
			{ p = v2(230, 170), down = false },
		}
		for index, step in steps do
			if step.down == nil then
				move(device, step.p)
			else
				send(device, step.p, btn, step.down, 0)
			end
			f.env.step(1 / 60)
			if index == 3 then
				expect(assert(began).Position):toEqual(v3(200, 82, 0))
			end
		end
		expect(deltas):toEqual {
			f.library.Vector3.zero,
			v3(200, 140, 0),
			f.library.Vector3.zero,
			v3(10, 10, 0),
			f.library.Vector3.zero,
			v3(20, 20, 0),
			f.library.Vector3.zero,
		}
	end)

	it("matches native pointer press and release delivery through coordinate hit testing", function(own)
		local f = owned(own)
		local log: { string }, began: unknown, ended: unknown = {}, nil, nil
		for _, object in { f.overlay, f.child, f.base } do
			for _, kind in { "InputBegan", "InputEnded" } do
				f.env.event(object, kind):Connect(function(value)
					local input = Environment.assertInstance(value)
					if input.UserInputType == f.library.Enum.UserInputType.MouseButton1 then
						table.insert(log, tostring(object.Name) .. "." .. kind)
						if kind == "InputBegan" then
							began = input
						else
							ended = input
						end
					end
				end)
			end
		end
		for _, event in { "MouseButton1Down", "MouseButton1Click", "MouseButton1Up", "Activated" } do
			f.env.event(f.base, event):Connect(function()
				table.insert(log, "Base." .. event)
			end)
		end
		f.click()
		expect(log):toEqual {
			"Base.MouseButton1Down",
			"Overlay.InputBegan",
			"Child.InputBegan",
			"Base.InputBegan",
			"Base.MouseButton1Click",
			"Base.MouseButton1Up",
			"Base.Activated",
			"Overlay.InputEnded",
			"Child.InputEnded",
			"Base.InputEnded",
		}
		local input = Environment.assertInstance(began)
		assert(
			began == ended
				and input:IsA "InputObject"
				and input.Position == f.library.Vector3.new(200, 82, 0)
				and input.UserInputState == f.library.Enum.UserInputState.End
		)
	end)

	it("handles inactive buttons, outside releases, and noninteractable ancestry", function(own)
		local f1 = owned(own)
		f1.base.Active = false
		local clicked, activated1 = counter(f1.env, f1.base, "MouseButton1Click"), counter(f1.env, f1.base, "Activated")
		f1.click()
		assert(clicked() == 1 and activated1() == 0)

		local f2 = owned(own)
		local activated2, ended = counter(f2.env, f2.base, "Activated"), 0
		f2.env.event(f2.base, "InputEnded"):Connect(function(value)
			if Environment.assertInstance(value).UserInputType == f2.library.Enum.UserInputType.MouseButton1 then
				ended += 1
			end
		end)
		f2.ptr(200, 140, true)
		f2.ptr(400, 300, false)
		assert(activated2() == 0 and ended == 1)

		local f3 = owned(own)
		f3.base.Interactable = false
		local baseB, childB = counter(f3.env, f3.base, "InputBegan"), counter(f3.env, f3.child, "InputBegan")
		f3.click()
		expect(f3.env.method(f3.gui, "GetGuiObjectsAtPosition")(f3.gui, 200, 82)):toEqual {
			f3.overlay,
			f3.child,
			f3.base,
		}
		assert(baseB() == 0 and childB() == 0)
	end)

	it("close cancels retained input, releases owned objects, and preserves later overrides", function(own)
		local f = pointerFixture()
		f.virtual()
		f.virtual()
		local baseline, activated = f.env.liveObjects(), counter(f.env, f.base, "Activated")
		f.ptr(200, 140, true)
		f.backend.close()
		f.backend.close()
		assert(
			f.service.CreateVirtualInput == nil
				and f.gui.GetGuiObjectsAtPosition == nil
				and activated() == 0
				and f.env.liveObjects() == baseline - 4
				and not pcall(f.ptr, 200, 140, false)
		)
		f.cleanup()
		assert(f.env.liveObjects() == 0 and f.env.liveConnections() == 0)

		local f2 = owned(own)
		local restore = f2.env.fakeOn(f2.service, "GetLastInputType", function(): string
			return "later-owner"
		end)
		f2.backend.close()
		expect((f2.env.method(f2.service, "GetLastInputType"))(f2.service)):toEqual "later-owner"
		restore()
		expect(f2.service.GetLastInputType):toEqual(nil)
	end)

	it("unsupported geometry fails before the next press", function(own)
		local f = owned(own)
		local presses = counter(f.env, f.base, "MouseButton1Down")
		f.click()
		f.base.Rotation, f.base.ClipsDescendants = 10, true
		f.click()
		expect(presses()):toEqual(2)
		f.base.SizeConstraint = "RelativeXX"
		f.click()
		expect(presses()):toEqual(3)
		f.env.defineClass("UITableLayout", { super = "Instance" })
		f.env.createInstance("UITableLayout", { Parent = f.base })
		assert(not pcall(f.ptr, 200, 140, true) and presses() == 3)
	end)

	it("rejects malformed keys, pointers and text and forwards typed input through registry", function()
		local badKeys: { unknown } = { {}, { code = "", down = true }, { code = "A", down = 1 } }
		for _, value in badKeys do
			expect((pcall(Input.key.input, value))):toEqual(false)
		end
		local badPointers: { unknown } = {
			{ x = math.huge, y = 1, button = "left", down = true },
			{ x = math.huge - math.huge, y = 1, button = "left", down = true },
			{ x = 1, y = 2, button = "extra", down = true },
			{ x = 1, y = 2, button = "left", down = "yes" },
		}
		for _, value in badPointers do
			expect((pcall(Input.pointer.input, value))):toEqual(false)
		end
		expect((pcall(Input.text.input, 1))):toEqual(false)
		expect(Input.pointer.input({ x = 0, y = -1, button = "middle", down = false }).y):toEqual(-1)

		local received: { string } = {}
		local registry = Input.registry {
			key = function(value)
				table.insert(received, value.code)
			end,
			pointer = function(value)
				table.insert(received, value.button)
			end,
			text = function(value)
				if value == "fail" then
					error "backend failure"
				end
				table.insert(received, value)
			end,
			close = function() end,
		}
		local function run(name: string, payload: unknown): unknown
			return registry.actions[name].run(
				payload,
				{ kind = "action", actor = "client", name = name, payload = payload, deadline = 10 }
			)
		end
		run("input.key", { code = "A", down = true })
		run("input.pointer", { x = 10, y = 20, button = "right", down = false })
		run("input.text", "hello")
		assert(
			table.concat(received, ",") == "A,right,hello"
				and not pcall(run, "input.text", "fail")
				and not pcall(run, "input.pointer", { x = math.huge })
				and #received == 3
		)
	end)
end)

return nil
