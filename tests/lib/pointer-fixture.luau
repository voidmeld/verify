--!strict

local Brief = require "../brief"

local W = require "../lib/input-world"

local Input = require "../../src/roblox/input-host"

local Environment = require "../../src/roblox/environment"

local Layout = require "../../src/roblox/ui-layout"

local Datatypes = require "../../src/roblox/datatypes"

local constant = Brief.constant

local function enumSpec(raw: { [string]: { unknown } }): { [string]: { { name: string, value: number } } }
	local enums: { [string]: { { name: string, value: number } } } = {}
	for k, list in raw do
		local items: { { name: string, value: number } } = {}
		for i = 1, #list, 2 do
			local n, v = list[i], list[i + 1]
			assert(type(n) == "string" and type(v) == "number")
			table.insert(items, { name = n, value = v })
		end
		enums[k] = items
	end
	return enums
end

local function cls(
	super: string?,
	creatable: boolean?,
	props: W.Tree?,
	events: { string }?,
	methods: W.Tree?
): Environment.ClassSpec
	return { super = super, creatable = creatable, properties = props, events = events, methods = methods }
end

local function pointerFixture(raise: boolean?)
	local lib = Datatypes.create {
		enums = enumSpec {
			UserInputType = { "MouseButton1", 0, "MouseMovement", 4 },
			UserInputState = { "Begin", 0, "Change", 1, "End", 2, "Cancel", 3 },
			KeyCode = {
				"None",
				0,
				"Tab",
				9,
				"Thumbstick1",
				1016,
				"MouseLeftButton",
				1026,
				"MousePosition",
				1033,
				"MouseDelta",
				1048,
			},
			InputActionType = { "Bool", 0, "Direction2D", 2 },
			InputBindingType = { "Automatic", 0, "Scriptable", 1 },
			ZIndexBehavior = { "Global", 0, "Sibling", 1 },
		},
	}
	local guiObj, inst =
		table.clone(Environment.BASIC_CLASSES.GuiObject), table.clone(Environment.BASIC_CLASSES.Instance)
	local gProps = table.clone(assert(guiObj.properties))
	gProps.Interactable, inst.super = true, "Object"
	guiObj.properties, guiObj.events =
		gProps, { "InputBegan", "InputChanged", "InputEnded", "MouseEnter", "MouseLeave", "MouseMoved" }
	local none, v0 = lib.Enum.KeyCode.None, lib.Vector3.new(0, 0, 0)
	local env = Environment.create {
		handlerErrors = if raise then "raise" else nil,
		undeclaredWrites = true,
		undeclaredReads = "nil",
		classes = {
			Object = cls(nil, false),
			Instance = inst,
			GuiObject = guiObj,
			BasePlayerGui = cls("Instance", false),
			PlayerGui = cls("BasePlayerGui", false),
			GuiButton = cls(
				"GuiObject",
				false,
				{ Active = true },
				{ "Activated", "MouseButton1Down", "MouseButton1Up", "MouseButton1Click" }
			),
			TextButton = cls "GuiButton",
			UserInputService = cls("Instance", false, nil, { "InputBegan", "InputChanged", "InputEnded" }),
			InputObject = cls("Instance", false, {
				Position = v0,
				Delta = v0,
				KeyCode = none,
				UserInputType = lib.Enum.UserInputType.MouseMovement,
				UserInputState = lib.Enum.UserInputState.Change,
			}),
			VirtualInput = cls("Object", false),
			InputContext = cls("Instance", nil, { Enabled = true, Sink = false, Priority = 0 }),
			InputAction = cls(
				"Instance",
				nil,
				{ Enabled = true, Type = lib.Enum.InputActionType.Bool },
				{ "Pressed", "Released", "StateChanged" },
				{ Fire = true }
			),
			InputBinding = cls("Instance", nil, {
				Type = lib.Enum.InputBindingType.Automatic,
				KeyCode = none,
				UIButton = false,
				Up = none,
				Down = none,
				Left = none,
				Right = none,
				Forward = none,
				Backward = none,
			}),
		},
	}
	local gui, service, u2 =
		env.createEngineInstance "PlayerGui", env.createEngineInstance "UserInputService", lib.UDim2.fromOffset
	local screen = env.createInstance("ScreenGui", { Parent = gui, ZIndexBehavior = lib.Enum.ZIndexBehavior.Global })
	local base = env.createInstance(
		"TextButton",
		{ Name = "Base", Parent = screen, Position = u2(180, 120), Size = u2(100, 80), ZIndex = 3 }
	)
	local child = env.createInstance(
		"Frame",
		{ Name = "Child", Parent = base, Position = u2(10, 10), Size = u2(40, 40), ZIndex = 4 }
	)
	local overlay = env.createInstance("Frame", {
		Name = "Overlay",
		Parent = screen,
		Position = u2(180, 120),
		Size = u2(100, 80),
		ZIndex = 5,
		BackgroundTransparency = 1,
	})
	local layout = Layout.attach(
		env,
		{ roots = constant { gui }, viewport = constant { X = 800, Y = 600 }, origin = constant { X = 0, Y = -58 } }
	)
	local backend = Input.simulated(env, {
		playerGui = gui,
		inputService = service,
		layout = layout,
		inset = constant { X = 0, Y = 58 },
		library = lib,
		activationWindowSeconds = 0.5,
	})
	local function ptr(x: number, y: number, down: boolean)
		backend.pointer { x = x, y = y, button = "left", down = down }
	end
	return {
		env = env,
		lib = lib,
		gui = gui,
		service = service,
		screen = screen,
		base = base,
		child = child,
		overlay = overlay,
		backend = backend,
		ptr = ptr,
		click = function(x: number?, y: number?, hold: number?)
			local px, py = x or 200, y or 140
			ptr(px, py, true)
			if hold then
				env.step(hold)
			end
			ptr(px, py, false)
		end,
		virtual = function()
			local d = Environment.assertObject(W.m(env, service, "CreateVirtualInput"))
			return d, env.method(d, "SendMousePosition"), env.method(d, "SendMouseButton")
		end,
		bind = function(bindProps: W.Props, kind: string?, ctxProps: W.Props?)
			local cp: W.Props = ctxProps or {}
			cp.Parent = gui
			local ctx = env.createInstance("InputContext", cp)
			local act =
				env.createInstance("InputAction", { Parent = ctx, Type = lib.Enum.InputActionType[kind or "Bool"] })
			bindProps.Parent = act
			return ctx, act, env.createInstance("InputBinding", bindProps)
		end,
		cleanup = function()
			backend.close()
			gui:Destroy()
			service:Destroy()
		end,
	}
end

local function owned(own: W.Own, raise: boolean?)
	local f = pointerFixture(raise)
	own(f.cleanup)
	return f
end

return { pointerFixture = pointerFixture, owned = owned }
