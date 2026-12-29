--!strict
local Actions = require "./input-actions"
local Context = require "./input-context"
local Environment = require "./environment"
local EnumTypes = require "./datatypes/enum"
local Fingers = require "./input-fingers"
local Inputs = require "./input-values"
local Keys = require "./input-keys"
local Mouse = require "./input-mouse"
local NativeInput = require "./native-input"
local Operations = require "./input-operations"

type Instance = Environment.Instance
type Position = Context.Position
export type Key = Inputs.Key
export type Pointer = Inputs.Pointer
export type Backend = Inputs.Backend
export type Driver = Inputs.Driver
export type Device = Inputs.Device
export type Touch = Inputs.Touch
export type Finger = Inputs.Finger
export type NativeOptions = NativeInput.Options
export type GuiTarget = NativeInput.GuiTarget
export type Simulated = Driver & {
	connectGamepad: () -> (),
	disconnectGamepad: () -> (),
	secondFinger: (Finger) -> (),
	device: () -> Device,
}
export type SimulatedOptions = Context.Options

local Parse, codeName = Inputs.parse, Actions.codeName
local TOUCH_PHASES: { [string]: Inputs.Phase } = { Begin = "begin", Change = "move", End = "end" }

local function simulated(env: Environment.Environment, options: SimulatedOptions): Simulated
	local gui, service, layout, activationWindow =
		options.playerGui, options.inputService, options.layout, options.activationWindowSeconds
	assert(gui:IsA "BasePlayerGui", "simulated pointer requires a BasePlayerGui")
	assert(service:IsA "UserInputService", "simulated pointer requires UserInputService")
	assert(
		type(activationWindow) == "number" and activationWindow > 0 and activationWindow < math.huge,
		"simulated pointer requires a finite positive activationWindowSeconds"
	)
	local inputTypes, keyCodes = options.library.Enum.UserInputType, options.library.Enum.KeyCode
	local context = Context.create(env, options)
	local state, reject, ensureOpen = context.state, context.reject, context.ensureOpen
	local install, later = context.install, context.later
	local keys, mouse, fingers = Keys.create(context), Mouse.create(context), Fingers.create(context)
	local function query<A..., R...>(object: Instance, name: string, answer: (A...) -> R...)
		install(object, name, function(_self: Instance, ...: A...): R...
			ensureOpen()
			return answer(...)
		end)
	end
	local function sendText(value: string)
		later(context.editor.deliver, value)
	end
	install(service, "CreateVirtualInput", function(): Environment.Object
		ensureOpen()
		local device = env.createEngineObject "VirtualInput"
		state.owned[#state.owned + 1] = device
		install(device, "SendPointerAction", function(_self: Environment.Object, at: Position, action: unknown)
			ensureOpen()
			fingers.pointer().send(at, Inputs.fields(action))
		end)
		install(device, "SendMousePosition", function(_self: Environment.Object, at: Position)
			if fingers.touchMode() then
				fingers.move(at)
			else
				ensureOpen()
				mouse.sendMove(at)
			end
		end)
		install(
			device,
			"SendMouseButton",
			function(_self: Environment.Object, at: Position, kind: unknown, down: boolean, count: number?)
				local btn = mouse.nameOf(kind)
				reject(btn == nil, "mouse button other than left, right and middle")
				reject(
					count ~= nil and (type(count) ~= "number" or count < 0 or count % 1 ~= 0),
					"non-integer activation count"
				)
				if fingers.touchMode() then
					reject(btn ~= "left", assert(btn) .. " mouse button in touch mode")
					fingers.press(at, down)
				else
					ensureOpen()
					mouse.sendButton(assert(btn), at, down)
				end
			end
		)
		install(device, "SendKey", function(_self: Environment.Object, down: boolean, code: unknown, _repeat: boolean)
			later(keys.key, { code = codeName(code), down = down })
		end)
		install(device, "SendTextInput", function(_self: Environment.Object, value: string)
			sendText(value)
		end)
		install(device, "SendTouch", function(_self: Environment.Object, id: number, phase: unknown, at: Position)
			local phaseName = codeName(phase)
			local moment = Parse.touch {
				id = id,
				x = at.X,
				y = at.Y,
				phase = assert(TOUCH_PHASES[phaseName], "SendTouch: invalid state " .. phaseName),
			}
			env.scheduler.arrive(function()
				if not state.closed then
					fingers.touch(moment)
				end
			end)
		end)
		return device
	end)
	query(service, "GetMouseLocation", function(): unknown
		return options.library.Vector2.new(state.position.X, state.position.Y)
	end)
	query(service, "GetLastInputType", function(): unknown
		return state.lastInput
	end)
	query(service, "IsKeyDown", function(code: unknown): boolean
		return context.heldKeys[EnumTypes.cast(keyCodes, code, 1).Name] == true
	end)
	query(service, "GetGamepadState", function(kind: unknown): { Instance }
		return keys.state(EnumTypes.cast(inputTypes, kind, 1))
	end)
	keys.attachVirtual()
	query(service, "GetKeysPressed", keys.pressed)
	query(service, "GetMouseButtonsPressed", mouse.pressed)
	query(service, "IsMouseButtonPressed", function(value: unknown): boolean
		local name = mouse.nameOf(EnumTypes.cast(inputTypes, value, 1))
		return name ~= nil and mouse.held[name]
	end)
	query(service, "IsGamepadButtonDown", function(value: unknown, code: unknown): boolean
		return EnumTypes.cast(inputTypes, value, 1) == inputTypes.Gamepad1
			and keys.isDown(EnumTypes.cast(keyCodes, code, 2))
	end)
	query(gui, "GetGuiObjectsAtPosition", function(x: number, y: number): { Instance }
		layout.step()
		return layout.objectsAtPosition(gui, x, y)
	end)
	local frame = env.heartbeat:Connect(function(seconds: number)
		fingers.frame(seconds)
		if not state.closed then
			mouse.retain()
		end
	end)
	local sim: Simulated
	sim = {
		key = function(value: Key)
			later(keys.key, Parse.key(value))
		end,
		text = sendText,
		pointer = function(value: Pointer)
			local cur = Parse.pointer(value)
			local at = { X = cur.x, Y = cur.y }
			if fingers.touchMode() then
				reject(cur.button ~= "left", cur.button .. " mouse button in touch mode")
				fingers.move(at)
				fingers.press(at, cur.down)
				return
			end
			context.bindings.validate "movement"
			mouse.press(cur.button, at, cur.down)
			mouse.move(at)
		end,
		move = function(value: Inputs.Point)
			ensureOpen()
			local cur = Parse.move(value)
			reject(fingers.touchMode(), "a mouse move in touch mode")
			local at = { X = cur.x, Y = cur.y }
			mouse.move(at)
		end,
		wheel = function(value: Inputs.Wheel)
			ensureOpen()
			local cur = Parse.wheel(value)
			reject(fingers.touchMode(), "a mouse wheel in touch mode")
			fingers.pointer().send({ X = cur.x, Y = cur.y }, { Wheel = cur.delta })
		end,
		touch = function(value: Touch)
			fingers.touch(Parse.touch(value))
		end,
		gamepad = function(value: Inputs.Control)
			keys.requireConnected()
			local cur = Parse.gamepad(value)
			keys.change(cur.button, 0, 0, if cur.down then 1 else 0)
		end,
		stick = function(value: Inputs.Stick)
			keys.requireConnected()
			local cur = Parse.stick(value)
			keys.change(cur.stick, cur.x, cur.y, 0)
		end,
		trigger = function(value: Inputs.Trigger)
			keys.requireConnected()
			local cur = Parse.trigger(value)
			keys.change(cur.trigger, 0, 0, cur.value)
		end,
		connectGamepad = keys.connect,
		disconnectGamepad = keys.disconnect,
		secondFinger = function(value: Finger)
			fingers.second(Parse.finger(value))
		end,
		device = function(): Device
			return Inputs.device(sim)
		end,
		close = function()
			if state.closed then
				return
			end
			frame:Disconnect()
			context.withdrawModifiers()
			fingers.close()
			keys.close()
			for i = #state.registrations, 1, -1 do
				state.registrations[i]()
			end
			table.clear(state.registrations)
			mouse.cancel()
			fingers.cancel()
			mouse.reset()
			context.reset()
			context.release()
			keys.reset()
		end,
	}
	return sim
end

return {
	screenCenter = NativeInput.screenCenter,
	key = Operations.operations.key,
	pointer = Operations.operations.pointer,
	text = Operations.operations.text,
	move = Operations.operations.move,
	wheel = Operations.operations.wheel,
	touch = Operations.operations.touch,
	gamepad = Operations.operations.gamepad,
	stick = Operations.operations.stick,
	trigger = Operations.operations.trigger,
	registry = Operations.registry,
	device = Inputs.device,
	native = NativeInput.native,
	simulated = simulated,
}
