--!strict

local Actions = require "./input-actions"
local Text = require "./input-text"
local Navigation = require "./input-navigation"

local Operations = require "./input-operations"
local Inputs = require "./input-values"
local Environment = require "./environment"
local Layout = require "./ui-layout"
local Datatypes = require "./datatypes"
local Values = require "./ui-values"
local EnumTypes = require "./datatypes/enum"
local Controls = require "./input-controls"
local Gamepad = require "./input-gamepad"
local NativeInput = require "./native-input"
local Touch = require "./input-touch"
local PointerInput = require "./input-pointer"
local VectorTypes = require "./datatypes/vector"
local Names = require "./datatypes/names"
local MODIFIERS = Actions.modifiers
local codeName = Actions.codeName
local FULL_DEFLECTION = 0.999
local PRESSED_THRESHOLD, RELEASED_THRESHOLD = 0.5, 0.2
local GESTURES = { "TouchPan", "TouchPinch", "TouchRotate", "TouchSwipe", "TouchTap" }
local MODIFIER_KEYS: { [string]: { string } } = {
	Shift = { "LeftShift", "RightShift" },
	Ctrl = { "LeftControl", "RightControl" },
	Alt = { "LeftAlt", "RightAlt" },
	Meta = { "LeftMeta", "RightMeta", "LeftSuper", "RightSuper" },
}

export type Key = Inputs.Key
export type Pointer = Inputs.Pointer
export type Backend = Inputs.Backend
export type Driver = Inputs.Driver
export type Device = Inputs.Device
export type Touch = Inputs.Touch
export type Finger = { x: number, y: number, down: boolean }
export type NativeOptions = NativeInput.Options
export type GuiTarget = NativeInput.GuiTarget
export type Simulated = Driver & {
	connectGamepad: () -> (),
	disconnectGamepad: () -> (),
	secondFinger: (Finger) -> (),
	device: () -> Device,
}
export type SimulatedOptions = {
	playerGui: Environment.Instance,
	inputService: Environment.Instance,
	layout: Layout.Controller,
	inset: () -> { X: number, Y: number },
	library: Datatypes.Library,
	activationWindowSeconds: number,
	read: ((Environment.Instance, string) -> unknown)?,
	virtualController: boolean?,
}
local Parse = Inputs.parse
local function finger(value: unknown): Finger
	local record = Inputs.fields(value)
	assert(type(record.x) == "number" and math.abs(record.x) < math.huge, "invalid finger x")
	assert(type(record.y) == "number" and math.abs(record.y) < math.huge, "invalid finger y")
	assert(type(record.down) == "boolean", "invalid finger state")
	return { x = record.x, y = record.y, down = record.down }
end
local function simulated(env: Environment.Environment, options: SimulatedOptions): Simulated
	type Instance = Environment.Instance
	type Position = { X: number, Y: number }
	local gui, service, layout = options.playerGui, options.inputService, options.layout
	assert(gui:IsA "BasePlayerGui", "simulated pointer requires a BasePlayerGui")
	assert(service:IsA "UserInputService", "simulated pointer requires UserInputService")
	local library = options.library
	local activationWindow = options.activationWindowSeconds
	assert(
		type(activationWindow) == "number" and activationWindow > 0 and activationWindow < math.huge,
		"simulated pointer requires a finite positive activationWindowSeconds"
	)
	local inputTypes, states = library.Enum.UserInputType, library.Enum.UserInputState
	local middleType = inputTypes:FromName "MouseButton3"
	local none = library.Enum.KeyCode.None
	local unknownKey = library.Enum.KeyCode:FromName "Unknown"
	local closed, held = false, false
	local position: Position = { X = 0, Y = 0 }
	local hoverPosition: Position = { X = 0, Y = 0 }
	local buttonPosition: Position = { X = 0, Y = 0 }
	local hovered: { Instance } = {}
	local pressed: { Instance } = {}
	local pressedButton: Instance? = nil
	local pressedText: Instance? = nil
	local textAnchor: number? = nil
	type Drag = { detector: Instance, origin: Position }
	local dragging: Drag? = nil
	type Activation = { released: number, count: number }
	local activations: { [Instance]: Activation } = {}
	do
		local weak = activations
		setmetatable(weak, { __mode = "ks" })
	end
	local owned: { Environment.Object } = {}
	local registrations: { () -> () } = {}
	local function install<O, A..., R...>(object: O, name: string, handler: (O, A...) -> R...)
		table.insert(registrations, env.fakeOn(object, name, handler))
	end
	local movement: Instance? = nil
	local buttonInput: Instance? = nil
	local lastInput: unknown = inputTypes.MouseMovement
	local function unsupported(reason: string): never
		error("unsupported_simulated_input: " .. reason, 0)
	end
	local function ensureOpen()
		assert(not closed, "input is closed")
	end
	local function inputChanged(kind: unknown)
		if lastInput ~= kind then
			lastInput = kind
			local event = service.LastInputTypeChanged
			if event ~= nil then
				env.fire(service, "LastInputTypeChanged", kind)
			end
		end
	end
	local function read(object: Instance, property: string): unknown
		return if options.read then options.read(object, property) else object[property]
	end
	local function button(object: Instance): boolean
		return object:IsA "GuiButton" or object:IsA "TextButton" or object:IsA "ImageButton"
	end
	local function interactable(object: Instance): boolean
		local current: Instance? = object
		while current and current ~= gui do
			if current:IsA "GuiObject" and read(current, "Interactable") == false then
				return false
			end
			current = current.Parent
		end
		return true
	end
	local stated: { [Instance]: boolean } = {}
	local hasStates, guiStates = pcall(function(): unknown
		return library.Enum.GuiState
	end)
	local function setState(object: Instance, name: string)
		local member = library.Enum.GuiState:FromName(name)
		if env.propertyOf(object, "GuiState") ~= member then
			env.poke(object, "GuiState", member)
		end
	end
	local function refreshStates()
		if not hasStates or guiStates == nil then
			return
		end
		local wanted: { [Instance]: string } = {}
		for _, object in hovered do
			if object:IsA "GuiObject" then
				wanted[object] = "Hover"
			end
		end
		if held then
			for _, object in pressed do
				if wanted[object] then
					wanted[object] = "Press"
				end
			end
		end
		for object in stated do
			if wanted[object] == nil and env.isAlive(object) then
				setState(object, if interactable(object) then "Idle" else "NonInteractable")
			end
		end
		table.clear(stated)
		for object, name in wanted do
			setState(object, name)
			stated[object] = true
		end
	end
	local reached: { [string]: true } = {}
	local bindings = Actions.attach(env, gui, reached, none, unknownKey, unsupported)
	local function hits(at: Position, source: "movement" | "button"): { Instance }
		ensureOpen()
		local function validate(object: Instance)
			if object:IsA "StyleLink" and options.read == nil then
				unsupported "StyleLink without effective input properties"
			end
			for _, child in object:GetChildren() do
				validate(child)
			end
		end
		validate(gui)
		bindings.validate(source)
		layout.step()
		local inset = options.inset()
		local result: { Instance } = {}
		for _, object in layout.objectsAtPosition(gui, at.X - inset.X, at.Y - inset.Y) do
			if interactable(object) then
				table.insert(result, object)
			end
		end
		return result
	end
	local function reachable(objects: { Instance }): { Instance }
		local result: { Instance } = {}
		local screen: Instance? = nil
		local sunk = false
		for _, object in objects do
			local owner = object:FindFirstAncestorWhichIsA "LayerCollector"
			if owner ~= screen then
				if sunk then
					break
				end
				screen = owner
			end
			table.insert(result, object)
			sunk = sunk or read(object, "Active") == true
		end
		return result
	end
	local function recipients(objects: { Instance }): ({ Instance }, Instance?)
		local result: { Instance } = {}
		for _, object in reachable(objects) do
			table.insert(result, object)
			if button(object) then
				return result, object
			end
		end
		return result, nil
	end
	local function touched(objects: { Instance }): Touch.Targets
		local hovered = reachable(objects)
		local received: { Instance } = {}
		local first: Instance? = nil
		local sunk = false
		for _, object in hovered do
			if not sunk then
				table.insert(received, object)
				sunk = read(object, "Active") == true
			end
			if first == nil and button(object) then
				first = object
			end
		end
		return { objects = objects, hovered = hovered, received = received, button = first, sunk = sunk }
	end
	local function processed(objects: { Instance }, isButton: boolean): boolean
		for _, object in objects do
			if read(object, "Active") == true or isButton and button(object) then
				return true
			end
		end
		return false
	end
	local function consumes(targets: { Instance }): boolean
		for _, object in targets do
			if button(object) or object:IsA "TextBox" or read(object, "Active") == true then
				return true
			end
		end
		return false
	end
	local function scrolling(objects: { Instance }): boolean
		for _, object in objects do
			if object:IsA "ScrollingFrame" or object:FindFirstAncestorWhichIsA "ScrollingFrame" ~= nil then
				return true
			end
		end
		return false
	end
	type BoundAction = Actions.BoundAction
	local heldKeys: { [string]: true } = {}
	local function fireAll(entries: { BoundAction }, value: unknown)
		for _, entry in entries do
			if env.isAlive(entry.action) then
				env.method(entry.action, "Fire")(entry.action, value)
			end
		end
	end
	local BOOL_ONLY = { Bool = true }
	local POSITION_ONLY = { ViewportPosition = true }
	local TOUCH_KINDS = { ViewportPosition = true, Bool = true }
	local deviceHeld: { [string]: { BoundAction } } = {}
	local function pressDevice(code: string, known: { [string]: boolean })
		local entries = bindings.device(code, "Bool", known)
		deviceHeld[code] = entries
		fireAll(entries, true)
	end
	local function releaseDevice(code: string)
		local entries = deviceHeld[code]
		deviceHeld[code] = nil
		if entries then
			fireAll(entries, false)
		end
	end
	local withdrawModifiers = env.provideModifierKeys(function(name: string): boolean
		local keys = MODIFIER_KEYS[name]
		if keys == nil then
			unsupported("ModifierKey " .. name)
		end
		for _, key in assert(keys) do
			if heldKeys[key] then
				return true
			end
		end
		return false
	end)
	local function input(kind: unknown): Instance
		local object = env.createEngineInstance "InputObject"
		table.insert(owned, object)
		env.poke(object, "UserInputType", kind)
		env.poke(object, "UserInputState", states.Change)
		env.poke(object, "KeyCode", none)
		env.poke(object, "Position", library.Vector3.new(0, 0, 0))
		env.poke(object, "Delta", library.Vector3.new(0, 0, 0))
		return object
	end
	local function update(object: Instance, at: Position, state: unknown)
		local inset = options.inset()
		env.poke(object, "Position", library.Vector3.new(at.X - inset.X, at.Y - inset.Y, 0))
		env.poke(object, "UserInputState", state)
	end
	local function gui2d(at: Position): unknown
		local inset = options.inset()
		return library.Vector2.new(at.X - inset.X, at.Y - inset.Y)
	end
	local function detectorFor(targets: { Instance }): Instance?
		for _, target in targets do
			for _, child in target:GetChildren() do
				if child:IsA "UIDragDetector" and read(child, "Enabled") ~= false then
					if tostring(read(child, "ResponseStyle")) ~= "Enum.UIDragDetectorResponseStyle.CustomOffset" then
						unsupported "UIDragDetector response other than CustomOffset"
					end
					local style = tostring(read(child, "DragStyle"))
					if style == "Enum.UIDragDetectorDragStyle.TranslateLine" then
						local axis = Values.vector(read(child, "DragAxis"))
						if axis.X == 0 and axis.Y == 0 or read(child, "ReferenceUIInstance") ~= nil then
							unsupported "UIDragDetector line axis or reference"
						end
						local ancestor: Instance? = target
						while ancestor and ancestor ~= gui do
							local scale = ancestor:FindFirstChildWhichIsA "UIScale"
							if
								ancestor:IsA "GuiObject" and read(ancestor, "Rotation") ~= 0
								or scale and read(scale, "Scale") ~= 1
							then
								unsupported "UIDragDetector transformed line axis"
							end
							ancestor = ancestor.Parent
						end
					elseif style ~= "Enum.UIDragDetectorDragStyle.TranslatePlane" then
						unsupported "UIDragDetector drag style other than translation"
					end
					for _, limit in { "MinDragTranslation", "MaxDragTranslation" } do
						local value = Values.dimensions(read(child, limit))
						if value.X.Scale ~= 0 or value.X.Offset ~= 0 or value.Y.Scale ~= 0 or value.Y.Offset ~= 0 then
							unsupported "UIDragDetector drag translation limits"
						end
					end
					return child
				end
			end
		end
		return nil
	end
	local function dragOffset(detector: Instance, x: number, y: number): unknown
		if tostring(read(detector, "DragStyle")) == "Enum.UIDragDetectorDragStyle.TranslateLine" then
			local axis = Values.vector(read(detector, "DragAxis"))
			local distance = (x * axis.X + y * axis.Y) / (axis.X * axis.X + axis.Y * axis.Y)
			x, y = axis.X * distance, axis.Y * distance
		end
		return library.UDim2.fromOffset(x, y)
	end
	local function dragTo(at: Position, signal: string)
		local active = dragging
		if active == nil or not env.isAlive(active.detector) then
			return
		end
		env.poke(
			active.detector,
			"DragUDim2",
			dragOffset(active.detector, at.X - active.origin.X, at.Y - active.origin.Y)
		)
		env.fire(active.detector, signal, gui2d(at))
	end
	local function move(at: Position, objects: { Instance })
		local object = movement or input(inputTypes.MouseMovement)
		movement = object
		update(object, at, states.Change)
		position, hoverPosition = at, at
		local before = hovered
		hovered = objects
		for _, target in objects do
			env.fire(target, "MouseMoved", at.X, at.Y)
		end
		for _, target in objects do
			if table.find(before, target) then
				env.fire(target, "InputChanged", object)
			end
		end
		for _, previous in before do
			if env.isAlive(previous) and not table.find(objects, previous) then
				env.fire(previous, "MouseLeave", at.X, at.Y)
				env.fire(previous, "InputEnded", object)
			end
		end
		for _, target in objects do
			if not table.find(before, target) then
				env.fire(target, "MouseEnter", at.X, at.Y)
				env.fire(target, "InputBegan", object)
			end
		end
		inputChanged(inputTypes.MouseMovement)
		env.fire(service, "InputChanged", object, processed(objects, false))
		fireAll(bindings.device("MousePosition", "ViewportPosition", POSITION_ONLY), library.Vector2.new(at.X, at.Y))
		if held and dragging then
			dragTo(at, "DragContinue")
		end
		refreshStates()
	end
	local editor = Text.attach(env, gui, service, read, button, options.inset, unsupported)
	local rightHeld, middleHeld = false, false
	local function admit(
		name: Inputs.Button,
		at: Position,
		down: boolean,
		left: boolean,
		right: boolean,
		middle: boolean
	)
		local objects = hits(at, "button")
		local targets, targetButton = recipients(objects)
		local current = if name == "left" then left elseif name == "right" then right else middle
		assert(down ~= current, "VirtualInput::SendMouseButton: duplicate button state.")
		if name == "middle" then
			if down and #objects > 0 then
				unsupported "middle mouse button pressed on a GuiObject"
			end
		elseif name == "right" and down and targetButton == nil and #targets > 0 then
			unsupported "right mouse button pressed on a GuiObject other than a button"
		elseif name == "left" and down then
			detectorFor(targets)
		end
		if name ~= "middle" and (name == "left" and right or name == "right" and left) then
			unsupported "simultaneous left and right mouse buttons"
		elseif name ~= "middle" and middle or name == "middle" and (left or right) then
			unsupported "simultaneous mouse buttons"
		end
	end
	local rightInput: Instance? = nil
	local rightPressed: { Instance } = {}
	local rightButton: Instance? = nil
	local function sendRight(at: Position, down: boolean)
		local objects = hits(at, "button")
		local targets, targetButton = recipients(objects)
		local object = rightInput or input(inputTypes.MouseButton2)
		rightInput = object
		update(object, at, if down then states.Begin else states.End)
		inputChanged(inputTypes.MouseButton2)
		if down then
			rightHeld, rightPressed, rightButton = true, targets, targetButton
			if targetButton then
				env.fire(targetButton, "MouseButton2Down", at.X, at.Y)
			end
			for _, target in targets do
				env.fire(target, "InputBegan", object)
			end
			env.fire(service, "InputBegan", object, processed(targets, true))
			if not consumes(targets) then
				pressDevice("MouseRightButton", BOOL_ONLY)
			end
		else
			rightHeld = false
			local original = rightButton
			rightButton = nil
			if original and env.isAlive(original) and original == targetButton then
				env.fire(original, "MouseButton2Click")
				env.fire(original, "MouseButton2Up", at.X, at.Y)
			end
			for _, target in rightPressed do
				if env.isAlive(target) then
					env.fire(target, "InputEnded", object)
				end
			end
			rightPressed = {}
			env.fire(service, "InputEnded", object, processed(targets, true))
			releaseDevice "MouseRightButton"
		end
	end
	local middleInput: Instance? = nil
	local function sendMiddle(at: Position, down: boolean)
		local objects = hits(at, "button")
		local object = middleInput or input(middleType)
		middleInput = object
		update(object, at, if down then states.Begin else states.End)
		inputChanged(middleType)
		middleHeld = down
		env.fire(service, if down then "InputBegan" else "InputEnded", object, processed(objects, true))
		if down then
			pressDevice("MouseMiddleButton", BOOL_ONLY)
		else
			releaseDevice "MouseMiddleButton"
		end
	end
	local function sendLeft(at: Position, down: boolean)
		local objects = hits(at, "button")
		local targets, targetButton = recipients(objects)
		local object = buttonInput or input(inputTypes.MouseButton1)
		buttonInput = object
		update(object, at, if down then states.Begin else states.End)
		env.poke(object, "Delta", library.Vector3.new(at.X - buttonPosition.X, at.Y - buttonPosition.Y, 0))
		buttonPosition = at
		inputChanged(inputTypes.MouseButton1)
		if down then
			held = true
			pressed, pressedButton = targets, targetButton
			local detector = detectorFor(targets)
			if detector then
				dragging = { detector = detector, origin = at }
				env.poke(detector, "DragUDim2", library.UDim2.fromOffset(0, 0))
				env.fire(detector, "DragStart", gui2d(at))
				if targetButton and detector.Parent == targetButton then
					pressedButton, targetButton = nil, nil
				end
			end
			if targetButton then
				env.fire(targetButton, "MouseButton1Down", at.X, at.Y)
				bindings.pressButton(targetButton, true)
			end
			local clicked = editor.target(reachable(objects))
			local cursor = if clicked and read(clicked, "TextEditable") ~= false
				then editor.cursor(clicked, at)
				else nil
			editor.focus(clicked, object, true)
			pressedText, textAnchor = clicked, cursor
			if clicked and cursor then
				env.poke(clicked, "CursorPosition", cursor)
				env.poke(clicked, "SelectionStart", cursor)
			end
			for _, target in targets do
				env.fire(target, "InputBegan", object)
			end
			env.fire(service, "InputBegan", object, processed(targets, true))
			if not consumes(targets) then
				pressDevice("MouseLeftButton", BOOL_ONLY)
			end
		else
			held = false
			local box, anchor = pressedText, textAnchor
			pressedText, textAnchor = nil, nil
			if box and anchor and env.isAlive(box) and editor.focused() == box and box.SelectionStart == anchor then
				env.poke(box, "SelectionStart", -1)
			end
			local dragged = dragging
			if dragged then
				dragTo(at, "DragEnd")
				dragging = nil
			end
			local original = pressedButton
			if original and env.isAlive(original) then
				bindings.pressButton(original, false)
			end
			local clicked = original ~= nil and env.isAlive(original) and original == targetButton
			if original and clicked then
				env.fire(original, "MouseButton1Click")
			end
			if
				targetButton
				and env.isAlive(targetButton)
				and not (dragged and dragged.detector.Parent == targetButton)
			then
				env.fire(targetButton, "MouseButton1Up", at.X, at.Y)
			end
			if original and clicked and env.isAlive(original) then
				if read(original, "Active") == true then
					local previous = activations[original]
					local released = env.now()
					local count = if previous and released - previous.released < activationWindow
						then previous.count + 1
						else 0
					activations[original] = { released = released, count = count }
					env.fire(original, "Activated", object, count)
				end
			end
			for _, target in pressed do
				if env.isAlive(target) then
					env.fire(target, "InputEnded", object)
				end
			end
			pressed, pressedButton = {}, nil
			env.fire(service, "InputEnded", object, processed(targets, true))
			releaseDevice "MouseLeftButton"
		end
		refreshStates()
	end
	local ANALOG: { [string]: boolean } = { Direction1D = true }
	local heldInputs: { [string]: Instance } = {}
	local keyActions: { [string]: { BoundAction } } = {}
	local selectionRepeats: { [string]: {} } = {}
	local function deliverComposite(code: string)
		local found: { BoundAction } = {}
		local seen: { [Instance]: boolean } = {}
		for _, property in { "Up", "Down", "Left", "Right" } do
			for _, entry in bindings.bound(code, "Direction2D", property) do
				if not seen[entry.action] then
					seen[entry.action] = true
					table.insert(found, entry)
				end
			end
		end
		table.sort(found, function(left, right)
			return Values.number(env.propertyOf(left.context, "Priority"))
				> Values.number(env.propertyOf(right.context, "Priority"))
		end)
		local sunk: number? = nil
		for _, entry in found do
			local priority = Values.number(env.propertyOf(entry.context, "Priority"))
			if sunk and priority < sunk then
				break
			end
			local x, y = 0, 0
			for _, binding in entry.action:GetChildren() do
				if not binding:IsA "InputBinding" then
					continue
				end
				local function held(property: string): number
					return if reached[codeName(env.propertyOf(binding, property))] then 1 else 0
				end
				local modifiers = true
				for _, property in MODIFIERS do
					local key = env.propertyOf(binding, property)
					if key ~= nil and key ~= none and key ~= unknownKey and not reached[codeName(key)] then
						modifiers = false
					end
				end
				if modifiers then
					local scale = Values.vector(env.propertyOf(binding, "Vector2Scale"))
					local dx = (held "Right" - held "Left") * scale.X
					local dy = (held "Up" - held "Down") * scale.Y
					local magnitude = math.sqrt(dx * dx + dy * dy)
					if env.propertyOf(binding, "ClampMagnitudeToOne") == true and magnitude > 1 then
						dx, dy = dx / magnitude, dy / magnitude
					end
					x, y = x + dx, y + dy
				end
			end
			env.method(entry.action, "Fire")(entry.action, library.Vector2.new(x, y))
			if env.propertyOf(entry.context, "Sink") == true then
				sunk = priority
			end
		end
	end
	local function deliverActions(code: string, down: boolean)
		reached[code] = if down then true else nil
		deliverComposite(code)
		if not down then
			for key, actions in keyActions do
				for _, entry in actions do
					if key ~= code and env.isAlive(entry.binding) then
						if
							codeName(env.propertyOf(entry.binding, "PrimaryModifier")) ~= code
							and codeName(env.propertyOf(entry.binding, "SecondaryModifier")) ~= code
						then
							continue
						end
					end
					if env.isAlive(entry.action) then
						env.method(entry.action, "Fire")(entry.action, false)
					end
				end
			end
			keyActions[code] = nil
			return
		end
		local actions: { BoundAction } = {}
		keyActions[code] = actions
		local sunk: number? = nil
		for _, entry in bindings.bound(code, nil, nil, if Controls.TRIGGERS[code] then ANALOG else nil) do
			local priority = Values.number(env.propertyOf(entry.context, "Priority"))
			if sunk and priority < sunk then
				break
			end
			local fire = env.method(entry.action, "Fire")
			fire(entry.action, down)
			table.insert(actions, entry)
			if env.propertyOf(entry.context, "Sink") == true then
				sunk = priority
			end
		end
	end
	local function releaseReached(code: string)
		if reached[code] then
			deliverActions(code, false)
		end
	end
	local function deliverAxis(code: string, object: Instance)
		local position = VectorTypes.expect3(env.propertyOf(object, "Position"), 1)
		local sunk: number? = nil
		for _, entry in bindings.bound(code, "Direction2D") do
			local priority = Values.number(env.propertyOf(entry.context, "Priority"))
			if sunk and priority < sunk then
				break
			end
			local magnitude = math.sqrt(position.X * position.X + position.Y * position.Y)
			if magnitude > 0 and magnitude < FULL_DEFLECTION then
				unsupported(
					code
						.. " held part way on a bound InputAction; how InputBinding.Deadzone shapes the value is not measured"
				)
			end
			local vectorScale = env.propertyOf(entry.binding, "Vector2Scale")
			local vector = if vectorScale == nil then { X = 1, Y = 1 } else Values.vector(vectorScale)
			local uniform = env.propertyOf(entry.binding, "Scale")
			local scale = if type(uniform) == "number" then uniform else 1
			env.method(entry.action, "Fire")(
				entry.action,
				library.Vector2.new(position.X * vector.X * scale, position.Y * vector.Y * scale)
			)
			if env.propertyOf(entry.context, "Sink") == true then
				sunk = priority
			end
		end
	end
	local triggerConsumed: { [string]: boolean } = {}
	local function settleTrigger(code: string, value: number)
		if value == 0 then
			triggerConsumed[code] = nil
			releaseReached(code)
		elseif not triggerConsumed[code] then
			local down: boolean? = nil
			for _, entry in bindings.bound(code, nil, nil, ANALOG) do
				local pressAt = Values.number(env.propertyOf(entry.binding, "PressedThreshold"))
				local releaseAt = math.min(Values.number(env.propertyOf(entry.binding, "ReleasedThreshold")), pressAt)
				local wanted = if reached[code] then value >= releaseAt else value > pressAt
				if down ~= nil and down ~= wanted then
					unsupported(code .. " value between the thresholds of two bindings")
				end
				down = wanted
			end
			if down == nil then
				down = if reached[code] then value >= RELEASED_THRESHOLD else value > PRESSED_THRESHOLD
			end
			if down and not reached[code] then
				deliverActions(code, true)
			elseif not down then
				releaseReached(code)
			end
		end
		local analog = bindings.device(code, "Direction1D")
		if #analog > 0 and (value == 0 or not triggerConsumed[code]) then
			if value > 0 and value < 1 then
				unsupported(
					code
						.. " held part way on a Direction1D InputAction; how InputBinding.Deadzone shapes the value is not measured"
				)
			end
			for _, entry in analog do
				env.method(entry.action, "Fire")(
					entry.action,
					value * Values.number(env.propertyOf(entry.binding, "Scale"))
				)
			end
		end
	end
	local directions: { [string]: { x: number, y: number, name: string } } = {
		Up = { x = 0, y = -1, name = "Up" },
		Down = { x = 0, y = 1, name = "Down" },
		Left = { x = -1, y = 0, name = "Left" },
		Right = { x = 1, y = 0, name = "Right" },
	}
	local navigation = Navigation.attach(env, gui, read)
	local selectionService = (gui:FindFirstAncestorWhichIsA "DataModel" or gui):FindFirstChildOfClass "GuiService"
	if selectionService then
		install(selectionService, "Select", function(self: Instance, scope: Instance)
			ensureOpen()
			assert(scope == gui or scope:IsDescendantOf(gui), "selection parent must belong to this PlayerGui")
			layout.step()
			navigation.selectIn(self, scope)
		end)
	end
	local function accept(selected: Instance, object: Instance)
		if interactable(selected) then
			if button(selected) then
				env.fire(selected, "Activated", object, 1)
			elseif selected:IsA "TextBox" and read(selected, "TextEditable") ~= false then
				env.method(selected, "CaptureFocus")(selected)
			end
		end
	end
	local letters: { [string]: string } = { W = "Up", A = "Left", S = "Down", D = "Right" }
	local function directionOf(code: string): { x: number, y: number, name: string }?
		return directions[code] or directions[letters[code] or ""]
	end
	local function deliverSelection(
		guiService: Instance,
		selected: Instance,
		code: string,
		object: Instance,
		down: boolean
	)
		local direction = directionOf(code)
		if down and direction then
			local target = navigation.navigate(selected, direction)
			if target then
				env.publish(guiService, "SelectedObject", target)
			end
		elseif down and code == "Escape" then
			env.publish(guiService, "SelectedObject", nil)
		end
		if code == "Return" and selected:IsA "TextBox" and read(selected, "TextEditable") ~= false then
			if down then
				accept(selected, object)
			end
			env.fire(service, if down then "InputBegan" else "InputEnded", object, not down and editor.focused() ~= nil)
			return
		end
		env.fire(service, if down then "InputBegan" else "InputEnded", object, true)
		if down and code == "Return" then
			accept(selected, object)
		end
	end
	local navigationKeys: { [string]: boolean } = {
		Return = true,
		Escape = true,
	}
	local function repeatSelection(code: string, token: {})
		if closed or selectionRepeats[code] ~= token then
			return
		end
		local guiService = (gui:FindFirstAncestorWhichIsA "DataModel" or gui):FindFirstChildOfClass "GuiService"
		local selected = if guiService then env.propertyOf(guiService, "SelectedObject") else nil
		if guiService and Environment.isInstance(selected) and not editor.focused() then
			local target = navigation.navigate(Environment.assertInstance(selected), assert(directionOf(code)))
			if target then
				env.publish(guiService, "SelectedObject", target)
			end
		end
		env.scheduler.delay(0.12, repeatSelection, code, token)
	end
	local controllerPress: Instance? = nil
	local triggerPress: Instance? = nil
	local triggerBegan: Instance? = nil
	local triggerClick: Instance? = nil
	local function endTrigger()
		local began, click = triggerBegan, triggerClick
		triggerBegan = nil
		if began and click and env.isAlive(began) then
			env.poke(click, "UserInputState", states.End)
			env.fire(began, "InputEnded", click)
		end
	end
	local stickDirection: string? = nil
	local controllerActive = options.virtualController == true
	local gamepad = Gamepad.create(env, library, input, function(event, object)
		local code = codeName(env.propertyOf(object, "KeyCode"))
		local direction = code:match "^DPad(.+)$"
		if event == "InputEnded" and direction then
			selectionRepeats[direction] = nil
		end
		if event == "InputEnded" and code == "Thumbstick1" then
			stickDirection = nil
		end
		if lastInput ~= inputTypes.Gamepad1 then
			lastInput = inputTypes.Gamepad1
			env.fire(service, "LastInputTypeChanged", lastInput)
		end
		if env.propertyOf(service, "PreferredInput") ~= library.Enum.PreferredInput.Gamepad then
			env.poke(service, "PreferredInput", library.Enum.PreferredInput.Gamepad)
		end
		local guiService = (gui:FindFirstAncestorWhichIsA "DataModel" or gui):FindFirstChildOfClass "GuiService"
		local selected = if guiService then env.propertyOf(guiService, "SelectedObject") else nil
		if guiService and Environment.isInstance(selected) then
			local target = Environment.assertInstance(selected)
			if code == "Thumbstick1" then
				local position = VectorTypes.expect3(env.propertyOf(object, "Position"), 1)
				if position.X ~= 0 and position.Y ~= 0 then
					unsupported "virtual controller diagonal thumbstick selection"
				end
				local tilt = math.abs(position.X + position.Y)
				if tilt > 0 and tilt < 1 then
					unsupported "thumbstick selection with the stick held part way"
				end
				local current = if position.X > 0
					then "Right"
					elseif position.X < 0 then "Left"
					elseif position.Y > 0 then "Up"
					elseif position.Y < 0 then "Down"
					else nil
				if current and current ~= stickDirection then
					local nextTarget = navigation.navigate(target, directions[current])
					if nextTarget then
						env.publish(guiService, "SelectedObject", nextTarget)
					end
				end
				stickDirection = current
				env.fire(service, event, object, true)
				return
			end
			local consumed = true
			if direction and directions[direction] then
				if event == "InputBegan" then
					local nextTarget = navigation.navigate(target, directions[direction])
					if nextTarget then
						env.publish(guiService, "SelectedObject", nextTarget)
					end
					local token = {}
					selectionRepeats[direction] = token
					env.scheduler.delay(0.5, repeatSelection, direction, token)
				end
			elseif code == "ButtonA" then
				if event == "InputBegan" then
					controllerPress = target
				elseif event == "InputEnded" then
					if controllerPress == target then
						accept(target, object)
					end
					controllerPress = nil
				end
			elseif code == "ButtonR2" then
				if event == "InputBegan" then
					triggerPress = target
					if button(target) and interactable(target) then
						local click = triggerClick or input(inputTypes.MouseButton1)
						triggerClick, triggerBegan = click, target
						env.poke(click, "UserInputState", states.Begin)
						env.fire(target, "InputBegan", click)
					end
				elseif event == "InputEnded" then
					local click = triggerClick
					if
						triggerPress == target
						and triggerBegan == target
						and click
						and button(target)
						and interactable(target)
					then
						triggerBegan = nil
						env.poke(click, "UserInputState", states.End)
						env.fire(target, "MouseButton1Click")
						env.fire(target, "Activated", click, 0)
						env.fire(target, "InputEnded", click)
					end
					endTrigger()
					triggerPress = nil
				end
			else
				consumed = false
			end
			if consumed then
				env.fire(service, event, object, true)
				if event == "InputBegan" and Controls.TRIGGERS[code] then
					triggerConsumed[code] = true
				end
				if event == "InputEnded" then
					releaseReached(code)
				end
				return
			end
		end
		if event == "InputEnded" and code == "ButtonA" then
			controllerPress = nil
		elseif event == "InputEnded" and code == "ButtonR2" then
			endTrigger()
			triggerPress = nil
		end
		env.fire(service, event, object, false)
		if code == "Thumbstick1" or code == "Thumbstick2" then
			deliverAxis(code, object)
		elseif Controls.TRIGGERS[code] then
			return
		elseif event == "InputBegan" then
			deliverActions(code, true)
		elseif event == "InputEnded" then
			releaseReached(code)
		end
	end, settleTrigger)
	local function requireGamepad()
		ensureOpen()
		if not controllerActive and env.propertyOf(service, "GamepadEnabled") ~= true then
			unsupported "controller input without a connected controller; call connectGamepad or use a controller device profile"
		end
	end
	local function playerList(): boolean
		local root = gui:FindFirstAncestorWhichIsA "DataModel"
		local starter = if root then root:FindFirstChildOfClass "StarterGui" else nil
		if starter == nil or type(starter.GetCoreGuiEnabled) ~= "function" then
			return true
		end
		local query = env.method(starter, "GetCoreGuiEnabled")
		local ok, enabled = pcall(query, starter, library.Enum.CoreGuiType.PlayerList)
		if not ok then
			local message = tostring(enabled)
			if
				message:find(
					"unsupported_method: StarterGui.GetCoreGuiEnabled is declared but has no simulation",
					1,
					true
				)
			then
				return true
			end
			error(enabled, 0)
		end
		return enabled ~= false
	end
	local function deliverKey(value: Key)
		if controllerActive then
			gamepad.key(value.code, value.down)
			return
		end
		local code = value.code
		local keyboard = inputTypes.Keyboard
		local member = library.Enum.KeyCode:FromName(code)
		if member == nil then
			unsupported("unknown KeyCode " .. code)
		end
		local object = input(keyboard)
		env.poke(object, "KeyCode", member)
		env.poke(object, "UserInputState", if value.down then states.Begin else states.End)
		inputChanged(keyboard)
		local box = editor.focused()
		if value.down then
			heldKeys[code] = true
			heldInputs[code] = object
		else
			heldKeys[code] = nil
			heldInputs[code] = nil
			selectionRepeats[code] = nil
		end
		if box then
			if value.down and code == "Backspace" and read(box, "TextEditable") ~= false then
				local current = tostring(box.Text)
				local start, finish = editor.range(box, current)
				if start == finish and start > 1 then
					start = utf8.offset(current, -1, start) or 1
				end
				if start ~= finish then
					box.Text = current:sub(1, start - 1) .. current:sub(finish)
					env.poke(box, "CursorPosition", start)
					env.poke(box, "SelectionStart", -1)
				end
			elseif value.down and code == "Return" then
				if (heldKeys.LeftShift or heldKeys.RightShift) and box.MultiLine == true then
					unsupported "Shift+Return in a multiline TextBox"
				end
				if box.MultiLine == true then
					editor.deliver "\n"
				else
					env.method(box, "ReleaseFocus")(box, true, object)
				end
			end
			env.fire(service, if value.down then "InputBegan" else "InputEnded", object, true)
			if not value.down then
				releaseReached(code)
			end
			return
		end
		local guiService = (gui:FindFirstAncestorWhichIsA "DataModel" or gui):FindFirstChildOfClass "GuiService"
		local selected = if guiService then env.propertyOf(guiService, "SelectedObject") else nil
		if guiService and Environment.isInstance(selected) and (directionOf(code) or navigationKeys[code]) then
			if value.down and directionOf(code) and selectionRepeats[code] == nil then
				local token = {}
				selectionRepeats[code] = token
				env.scheduler.delay(0.5, repeatSelection, code, token)
			end
			deliverSelection(guiService, Environment.assertInstance(selected), code, object, value.down)
			if not value.down then
				releaseReached(code)
			end
			return
		end
		env.fire(service, if value.down then "InputBegan" else "InputEnded", object, false)
		if not value.down then
			releaseReached(code)
		elseif code ~= "Escape" and not (code == "Tab" and playerList()) then
			deliverActions(code, true)
		end
	end
	local function sendKeyLater(value: Key)
		ensureOpen()
		env.scheduler.arrive(function()
			if not closed then
				deliverKey(value)
			end
		end)
	end
	local function press(name: Inputs.Button, at: Position, down: boolean)
		admit(name, at, down, held, rightHeld, middleHeld)
		position = at
		if name == "left" then
			sendLeft(at, down)
		elseif name == "right" then
			sendRight(at, down)
		else
			sendMiddle(at, down)
		end
	end
	local queued: { { name: Inputs.Button, at: Position, down: boolean } } = {}
	local travelled: Position? = nil
	local waiting = false
	local function deliverMouse()
		local presses, at = queued, travelled
		queued, travelled, waiting = {}, nil, false
		if closed then
			return
		end
		for _, sent in presses do
			press(sent.name, sent.at, sent.down)
			env.scheduler.drain(100)
		end
		if at then
			move(at, reachable(hits(at, "movement")))
		end
	end
	local function awaitMouse()
		if not waiting then
			waiting = true
			env.scheduler.arrive(deliverMouse)
		end
	end
	local function sendMoveLater(at: Position)
		ensureOpen()
		hits(at, "movement")
		travelled = at
		awaitMouse()
	end
	local function sendButtonLater(name: Inputs.Button, at: Position, down: boolean)
		ensureOpen()
		local current = { left = held, right = rightHeld, middle = middleHeld }
		for _, sent in queued do
			current[sent.name] = sent.down
		end
		admit(name, at, down, current.left, current.right, current.middle)
		table.insert(queued, { name = name, at = at, down = down })
		awaitMouse()
	end
	local function sendTextLater(value: string)
		ensureOpen()
		env.scheduler.arrive(function()
			if not closed then
				editor.deliver(value)
			end
		end)
	end
	local prepared, problem = pcall(function()
		movement = input(inputTypes.MouseMovement)
		local preparedButton = input(inputTypes.MouseButton1)
		buttonInput = preparedButton
		env.poke(preparedButton, "UserInputState", states.End)
	end)
	if not prepared then
		for _, object in owned do
			if env.isAlive(object) then
				env.releaseObject(object)
			end
		end
		error(problem, 0)
	end
	local function touchMode(): boolean
		return env.propertyOf(service, "TouchEnabled") == true and env.propertyOf(service, "MouseEnabled") == false
	end
	local function touchPoint(at: Position): Position
		local root = gui:FindFirstAncestorWhichIsA "DataModel"
		local guiService = root and root:FindFirstChildOfClass "GuiService"
		assert(guiService, "touch input requires GuiService")
		local getArea = env.method(guiService, "GetInsetArea")
		local area = getArea(guiService, library.Enum.ScreenInsets.None)
		assert(Datatypes.typeName(area) == "Rect", "GetInsetArea must return a Rect")
		local minimum = Values.vector(Names.fields(area).Min)
		return { X = at.X + minimum.X, Y = at.Y + minimum.Y }
	end
	type Rate = { code: string, kind: string, known: { [string]: boolean }?, x: number, y: number, live: boolean }
	local wheelRate: Rate = { code = "MouseWheel", kind = "Direction1D", x = 0, y = 0, live = false }
	local deltaRate: Rate =
		{ code = "TouchDelta", kind = "Direction2D", known = { Direction2D = true }, x = 0, y = 0, live = false }
	local pinchRate: Rate =
		{ code = "TouchPinch", kind = "Direction1D", known = { Direction1D = true }, x = 0, y = 0, live = false }
	local function flush(rate: Rate, seconds: number)
		local value: unknown
		if rate.x ~= 0 or rate.y ~= 0 then
			value = if rate.kind == "Direction1D"
				then rate.x / seconds
				else library.Vector2.new(rate.x / seconds, rate.y / seconds)
			rate.x, rate.y, rate.live = 0, 0, true
		elseif rate.live then
			value = if rate.kind == "Direction1D" then 0 else library.Vector2.new(0, 0)
			rate.live = false
		else
			return
		end
		fireAll(bindings.device(rate.code, rate.kind, rate.known), value)
	end
	local function wheelInput(objects: { Instance }, amount: number)
		if #objects == 0 then
			wheelRate.x += amount
			return
		end
		local targets = recipients(objects)
		for _, object in targets do
			if button(object) or read(object, "Active") == true then
				return
			end
		end
		if scrolling(objects) then
			return
		end
		for _, object in targets do
			if object:IsA "TextBox" and #bindings.device("MouseWheel", "Direction1D") > 0 then
				unsupported "MouseWheel InputAction over a TextBox that is not Active"
			end
		end
		wheelRate.x += amount
	end
	local pointerInput: PointerInput.Controller? = nil
	local function pointerController(): PointerInput.Controller
		if pointerInput == nil then
			pointerInput = PointerInput.create(env, {
				service = service,
				library = library,
				input = input,
				hits = function(at)
					return hits(at, "movement")
				end,
				inset = options.inset,
				read = read,
				changed = function()
					if lastInput ~= inputTypes.MouseWheel then
						lastInput = inputTypes.MouseWheel
						env.fire(service, "LastInputTypeChanged", lastInput)
					end
				end,
				wheel = wheelInput,
			})
		end
		return assert(pointerInput)
	end
	local touchActivations: Touch.Activations = {}
	local touchOptions: Touch.Options = {
		activations = touchActivations,
		service = service,
		activationWindowSeconds = activationWindow,
		library = library,
		createInput = input,
		targets = function(at)
			local inset = options.inset()
			return touched(hits({ X = at.X + inset.X, Y = at.Y + inset.Y }, "button"))
		end,
		scroll = function(objects, x, y)
			return pointerController().drag(objects, x, y)
		end,
		focus = function(clicked, object)
			editor.focus(clicked, object)
		end,
		toScreen = function(at)
			local inset = options.inset()
			return { X = at.X + inset.X, Y = at.Y + inset.Y }
		end,
		detector = detectorFor,
		dragOffset = dragOffset,
		read = read,
		changed = function()
			if lastInput ~= inputTypes.Touch then
				lastInput = inputTypes.Touch
				env.fire(service, "LastInputTypeChanged", lastInput)
			end
		end,
	}
	local touch = Touch.create(env, touchOptions)
	type Contact = { at: Position, object: Instance, reach: boolean }
	local first: Position? = nil
	local firstReach = false
	local second: Contact? = nil
	local NO_TOUCH = { X = -1, Y = -1 }
	local function touchObjects(point: Position): { Instance }
		local inset = options.inset()
		return hits({ X = point.X + inset.X, Y = point.Y + inset.Y }, "button")
	end
	local function reaches(objects: { Instance }): boolean
		return not consumes((recipients(objects))) and not scrolling(objects)
	end
	local function touchPosition(at: Position)
		fireAll(bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS), library.Vector2.new(at.X, at.Y))
	end
	local function distance(left: Position, right: Position): number
		return math.sqrt((left.X - right.X) ^ 2 + (left.Y - right.Y) ^ 2)
	end
	local function pinch(before: number, after: number)
		local other = assert(second)
		if not (firstReach and other.reach) then
			if #bindings.device("TouchPinch", "Direction1D", pinchRate.known) > 0 then
				unsupported "TouchPinch with a finger that began on an input-consuming GuiObject"
			end
			return
		end
		pinchRate.x += after - before
	end
	local function touchActionsBound(): boolean
		return #bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS) > 0
			or #bindings.device("TouchPosition", "Bool", TOUCH_KINDS) > 0
			or #bindings.device("TouchPinch", "Direction1D", pinchRate.known) > 0
			or #bindings.device("TouchDelta", "Direction2D", deltaRate.known) > 0
	end
	type Contacting = { at: Position, controller: Touch.Controller, reach: boolean }
	local contacts: { [number]: Contacting } = {}
	local contactCount = 0
	local primaryId: number? = nil
	local function contactMoved(moving: Position, before: Position, after: Position, reach: boolean)
		if contactCount ~= 1 or not firstReach and not reach then
			return
		end
		if not (firstReach and reach) then
			if #bindings.device("TouchPinch", "Direction1D", pinchRate.known) > 0 then
				unsupported "TouchPinch with a finger that began on an input-consuming GuiObject"
			end
			return
		end
		pinchRate.x += distance(after, moving) - distance(before, moving)
	end
	local function touchMoved(at: Position)
		position = at
		local previous = first
		touch.move(touchPoint(at))
		if previous == nil or previous.X == at.X and previous.Y == at.Y then
			return
		end
		first = at
		if contactCount > 0 then
			for _, contact in contacts do
				contactMoved(contact.at, previous, at, contact.reach)
			end
			return
		end
		local other = second
		if other then
			pinch(distance(previous, other.at), distance(at, other.at))
		elseif firstReach then
			touchPosition(at)
			deltaRate.x += at.X - previous.X
			deltaRate.y += at.Y - previous.Y
		end
	end
	local function touchPressed(at: Position, down: boolean)
		local point = touchPoint(at)
		if not down then
			if second then
				unsupported "lifting the first touch while a second touch is down"
			end
			touch.press(point, false)
			if firstReach then
				touchPosition(NO_TOUCH)
				releaseDevice "TouchPosition"
			end
			first, firstReach = nil, false
			return
		end
		local objects = touchObjects(point)
		touch.press(point, true)
		first, firstReach = at, reaches(objects)
		if firstReach then
			touchPosition(at)
			pressDevice("TouchPosition", TOUCH_KINDS)
		end
	end
	local function beginContact(id: number, at: Position)
		if second then
			unsupported "touch ids together with secondFinger"
		end
		for _, name in GESTURES do
			if env.connectionsOf(env.event(service, name)) > 0 then
				unsupported("a " .. name .. " listener during a touch with several fingers")
			end
		end
		local point = touchPoint(at)
		local objects = touchObjects(point)
		if touchActionsBound() then
			if primaryId == nil or contactCount > 0 then
				unsupported "touch InputActions with more than two fingers or after the first finger lifted"
			end
			if #bindings.device("TouchDelta", "Direction2D", deltaRate.known) > 0 then
				unsupported "TouchDelta during a two-finger touch"
			end
			if not firstReach or #objects > 0 then
				unsupported "touch InputActions when either finger begins on a GuiObject"
			end
		end
		local controller = Touch.create(env, touchOptions)
		controller.press(point, true)
		local frames = touch.scrolls()
		for _, contact in contacts do
			for _, frame in contact.controller.scrolls() do
				table.insert(frames, frame)
			end
		end
		for _, frame in controller.scrolls() do
			if table.find(frames, frame) then
				unsupported "two fingers in one ScrollingFrame"
			end
		end
		contacts[id] = { at = at, controller = controller, reach = #objects == 0 }
		contactCount += 1
		if contactCount == 1 and primaryId ~= nil and firstReach then
			touchPosition(NO_TOUCH)
			releaseDevice "TouchPosition"
		end
	end
	local function touchFinger(value: Touch)
		ensureOpen()
		if not touchMode() then
			unsupported "a touch outside touch mode"
		end
		local at = { X = value.x, Y = value.y }
		local contact = contacts[value.id]
		local known = primaryId == value.id or contact ~= nil
		if value.phase == "begin" then
			if known then
				error(("touch %d is already down"):format(value.id), 0)
			end
			if primaryId == nil and contactCount == 0 then
				touchPressed(at, true)
				primaryId = value.id
			else
				beginContact(value.id, at)
			end
			return
		end
		if not known then
			error(("touch %d is not down"):format(value.id), 0)
		end
		if contact == nil then
			touchMoved(at)
			if value.phase == "end" then
				if contactCount > 0 and touchActionsBound() then
					unsupported "lifting the first touch while a second touch is down"
				end
				if contactCount > 0 then
					firstReach = false
				end
				touchPressed(at, false)
				primaryId = nil
			end
			return
		end
		local before = contact.at
		if before.X ~= at.X or before.Y ~= at.Y then
			contact.controller.move(touchPoint(at))
			contact.at = at
			if first then
				contactMoved(first, before, at, contact.reach)
			end
		end
		if value.phase == "end" then
			contact.controller.press(touchPoint(at), false)
			contacts[value.id] = nil
			contactCount -= 1
			if contactCount == 0 and first and firstReach then
				touchPosition(first)
				pressDevice("TouchPosition", TOUCH_KINDS)
			end
		end
	end
	local function secondFinger(value: Finger)
		ensureOpen()
		if contactCount > 0 then
			unsupported "secondFinger together with touch ids"
		end
		if not touchMode() then
			unsupported "a second finger outside touch mode"
		end
		local primary = first
		if primary == nil then
			unsupported "a second finger without a first touch"
		end
		local at = { X = value.x, Y = value.y }
		local point = touchPoint(at)
		local other = second
		local objects = touchObjects(point)
		local gameProcessed = touched(objects).sunk
		if other == nil then
			if not value.down then
				unsupported "lifting an absent second finger"
			end
			if #bindings.device("TouchDelta", "Direction2D", deltaRate.known) > 0 then
				unsupported "TouchDelta during a two-finger touch"
			end
			if
				(not firstReach or #objects > 0)
				and (
					#bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS) > 0
					or #bindings.device("TouchPosition", "Bool", TOUCH_KINDS) > 0
					or #bindings.device("TouchPinch", "Direction1D", pinchRate.known) > 0
				)
			then
				unsupported "a second finger with a touch that began on a GuiObject"
			end
			local object = input(inputTypes.Touch)
			env.poke(object, "Position", library.Vector3.new(point.X, point.Y, 0))
			env.poke(object, "UserInputState", states.Begin)
			second = { at = at, object = object, reach = #objects == 0 }
			inputChanged(inputTypes.Touch)
			env.fire(service, "InputBegan", object, gameProcessed)
			env.fire(service, "TouchStarted", object, gameProcessed)
			if firstReach then
				touchPosition(NO_TOUCH)
				releaseDevice "TouchPosition"
			end
			return
		end
		local object = other.object
		if at.X ~= other.at.X or at.Y ~= other.at.Y then
			local before = distance(assert(primary), other.at)
			local origin = touchPoint(other.at)
			env.poke(object, "Delta", library.Vector3.new(point.X - origin.X, point.Y - origin.Y, 0))
			env.poke(object, "Position", library.Vector3.new(point.X, point.Y, 0))
			env.poke(object, "UserInputState", states.Change)
			other.at = at
			env.fire(service, "InputChanged", object, gameProcessed)
			env.fire(service, "TouchMoved", object, gameProcessed)
			pinch(before, distance(assert(primary), at))
		end
		if value.down then
			return
		end
		env.poke(object, "Delta", library.Vector3.new(0, 0, 0))
		env.poke(object, "UserInputState", states.End)
		second = nil
		env.fire(service, "InputEnded", object, gameProcessed)
		env.fire(service, "TouchEnded", object, gameProcessed)
		if firstReach then
			touchPosition(assert(first))
			pressDevice("TouchPosition", TOUCH_KINDS)
		end
	end
	local function createDevice(): Environment.Object
		local device = env.createEngineObject "VirtualInput"
		table.insert(owned, device)
		install(device, "SendPointerAction", function(_self: Environment.Object, at: Position, action: unknown)
			ensureOpen()
			pointerController().send(at, Inputs.fields(action))
		end)
		install(device, "SendMousePosition", function(_self: Environment.Object, at: Position)
			if touchMode() then
				touchMoved(at)
			else
				sendMoveLater(at)
			end
		end)
		install(
			device,
			"SendMouseButton",
			function(_self: Environment.Object, at: Position, kind: unknown, down: boolean, count: number?)
				local left = kind == inputTypes.MouseButton1
				local middle = not left and middleType ~= nil and kind == middleType
				local right = not left and not middle
				if right and kind ~= inputTypes.MouseButton2 then
					unsupported "mouse button other than left, right and middle"
				end
				if count ~= nil and (type(count) ~= "number" or count < 0 or count % 1 ~= 0) then
					unsupported "non-integer activation count"
				end
				if touchMode() then
					if right or middle then
						unsupported((if right then "right" else "middle") .. " mouse button in touch mode")
					end
					touchPressed(at, down)
				else
					sendButtonLater(if middle then "middle" elseif right then "right" else "left", at, down)
				end
			end
		)
		install(device, "SendKey", function(_self: Environment.Object, down: boolean, code: unknown, _repeat: boolean)
			sendKeyLater { code = codeName(code), down = down }
		end)
		install(device, "SendTextInput", function(_self: Environment.Object, value: string)
			sendTextLater(value)
		end)
		install(device, "SendTouch", function(_self: Environment.Object, id: number, state: unknown, at: Position)
			local phase = codeName(state)
			assert(phase == "Begin" or phase == "Change" or phase == "End", "SendTouch: invalid state " .. phase)
			local moment = Parse.touch {
				id = id,
				x = at.X,
				y = at.Y,
				phase = if phase == "Begin" then "begin" elseif phase == "Change" then "move" else "end",
			}
			env.scheduler.arrive(function()
				if not closed then
					touchFinger(moment)
				end
			end)
		end)
		return device
	end
	install(service, "CreateVirtualInput", function(): Environment.Object
		ensureOpen()
		return createDevice()
	end)
	install(service, "GetMouseLocation", function(): unknown
		ensureOpen()
		return library.Vector2.new(position.X, position.Y)
	end)
	install(service, "GetLastInputType", function(): unknown
		ensureOpen()
		return lastInput
	end)
	install(service, "IsKeyDown", function(_self: Instance, code: unknown): boolean
		ensureOpen()
		return heldKeys[EnumTypes.cast(library.Enum.KeyCode, code, 1).Name] == true
	end)
	install(service, "GetGamepadState", function(_self: Instance, kind: unknown): { Instance }
		ensureOpen()
		return gamepad.state(EnumTypes.cast(inputTypes, kind, 1))
	end)
	local previousGamepad = env.propertyOf(service, "GamepadEnabled")
	local previousPreferred = env.propertyOf(service, "PreferredInput")
	local pluggedGamepad, pluggedPreferred = previousGamepad, previousPreferred
	local connectedQueries: { () -> () } = {}
	local function answerConnected()
		table.insert(
			connectedQueries,
			env.fakeOn(service, "GetConnectedGamepads", function(): { unknown }
				ensureOpen()
				return { inputTypes.Gamepad1 }
			end)
		)
		table.insert(
			connectedQueries,
			env.fakeOn(service, "GetGamepadConnected", function(_self: Instance, kind: unknown): boolean
				ensureOpen()
				return EnumTypes.cast(inputTypes, kind, 1) == inputTypes.Gamepad1
			end)
		)
	end
	local function forgetConnected()
		for ordinal = #connectedQueries, 1, -1 do
			connectedQueries[ordinal]()
		end
		table.clear(connectedQueries)
	end
	if options.virtualController then
		env.poke(service, "GamepadEnabled", true)
		env.poke(service, "PreferredInput", library.Enum.PreferredInput.Gamepad)
		answerConnected()
	end
	local function connectGamepad()
		ensureOpen()
		if controllerActive then
			unsupported "a second virtual controller"
		end
		controllerActive = true
		pluggedGamepad = env.propertyOf(service, "GamepadEnabled")
		pluggedPreferred = env.propertyOf(service, "PreferredInput")
		answerConnected()
		env.poke(service, "GamepadEnabled", true)
		env.fire(service, "GamepadConnected", inputTypes.Gamepad1)
	end
	local function disconnectGamepad()
		ensureOpen()
		if not controllerActive then
			unsupported "disconnecting an absent virtual controller"
		end
		controllerActive = false
		forgetConnected()
		env.poke(service, "GamepadEnabled", pluggedGamepad)
		env.poke(service, "PreferredInput", pluggedPreferred)
		env.fire(service, "GamepadDisconnected", inputTypes.Gamepad1)
	end
	install(service, "GetKeysPressed", function(): { Instance }
		ensureOpen()
		local pressedKeys: { Instance } = {}
		for _, object in heldInputs do
			table.insert(pressedKeys, object)
		end
		table.sort(pressedKeys, function(left, right)
			return EnumTypes.itemValue(env.propertyOf(left, "KeyCode")).Value
				< EnumTypes.itemValue(env.propertyOf(right, "KeyCode")).Value
		end)
		return pressedKeys
	end)
	install(service, "GetMouseButtonsPressed", function(): { Instance }
		ensureOpen()
		local buttons: { Instance } = {}
		if held and buttonInput then
			table.insert(buttons, buttonInput)
		end
		if rightHeld and rightInput then
			table.insert(buttons, rightInput)
		end
		if middleHeld and middleInput then
			table.insert(buttons, middleInput)
		end
		return buttons
	end)
	install(service, "IsMouseButtonPressed", function(_self: Instance, value: unknown): boolean
		ensureOpen()
		local kind = EnumTypes.cast(inputTypes, value, 1)
		if kind == inputTypes.MouseButton1 then
			return held
		end
		return rightHeld and kind == inputTypes.MouseButton2 or middleHeld and kind == middleType
	end)
	install(service, "IsGamepadButtonDown", function(_self: Instance, value: unknown, code: unknown): boolean
		ensureOpen()
		local kind = EnumTypes.cast(inputTypes, value, 1)
		local control = EnumTypes.cast(library.Enum.KeyCode, code, 2)
		return kind == inputTypes.Gamepad1 and gamepad.isDown(control)
	end)
	install(gui, "GetGuiObjectsAtPosition", function(_self: Instance, x: number, y: number): { Instance }
		ensureOpen()
		layout.step()
		return layout.objectsAtPosition(gui, x, y)
	end)
	local frame = env.heartbeat:Connect(function(seconds: number)
		if pointerInput then
			pointerInput.step()
		end
		if not closed and seconds > 0 then
			flush(wheelRate, seconds)
			flush(deltaRate, seconds)
			flush(pinchRate, seconds)
		end
		if not closed and #hovered > 0 then
			layout.step()
			local inset = options.inset()
			local objects = layout.objectsAtPosition(gui, hoverPosition.X - inset.X, hoverPosition.Y - inset.Y, hovered)
			local retained: { Instance } = {}
			for _, object in hovered do
				if table.find(objects, object) and interactable(object) then
					table.insert(retained, object)
				end
			end
			hovered = retained
		end
	end)
	local function pointerSend(value: Pointer)
		local current = Parse.pointer(value)
		local at = { X = current.x, Y = current.y }
		if touchMode() then
			if current.button ~= "left" then
				unsupported(current.button .. " mouse button in touch mode")
			end
			touchMoved(at)
			touchPressed(at, current.down)
			return
		end
		bindings.validate "movement"
		press(current.button, at, current.down)
		move(at, reachable(hits(at, "movement")))
	end
	local function movePointer(value: Inputs.Point)
		ensureOpen()
		local current = Parse.move(value)
		if touchMode() then
			unsupported "a mouse move in touch mode"
		end
		local at = { X = current.x, Y = current.y }
		move(at, reachable(hits(at, "movement")))
	end
	local function turnWheel(value: Inputs.Wheel)
		ensureOpen()
		local current = Parse.wheel(value)
		if touchMode() then
			unsupported "a mouse wheel in touch mode"
		end
		pointerController().send({ X = current.x, Y = current.y }, { Wheel = current.delta })
	end
	local function pressControl(value: Inputs.Control)
		requireGamepad()
		local current = Parse.gamepad(value)
		gamepad.change(current.button, 0, 0, if current.down then 1 else 0)
	end
	local function tiltStick(value: Inputs.Stick)
		requireGamepad()
		local current = Parse.stick(value)
		gamepad.change(current.stick, current.x, current.y, 0)
	end
	local function pullTrigger(value: Inputs.Trigger)
		requireGamepad()
		local current = Parse.trigger(value)
		gamepad.change(current.trigger, 0, 0, current.value)
	end
	local driver: Driver = {
		key = function(value: Key)
			sendKeyLater(Parse.key(value))
		end,
		text = sendTextLater,
		pointer = pointerSend,
		move = movePointer,
		wheel = turnWheel,
		touch = function(value: Touch)
			touchFinger(Parse.touch(value))
		end,
		gamepad = pressControl,
		stick = tiltStick,
		trigger = pullTrigger,
		close = function()
			if closed then
				return
			end
			frame:Disconnect()
			withdrawModifiers()
			if pointerInput then
				pointerInput.close()
			end
			touch.close()
			for _, contact in contacts do
				contact.controller.close()
			end
			table.clear(contacts)
			contactCount, primaryId = 0, nil
			if controllerActive then
				env.poke(service, "GamepadEnabled", previousGamepad)
				env.poke(service, "PreferredInput", previousPreferred)
			end
			controllerActive = false
			forgetConnected()
			closed = true
			for ordinal = #registrations, 1, -1 do
				registrations[ordinal]()
			end
			table.clear(registrations)
			if held and buttonInput then
				env.poke(buttonInput, "UserInputState", states.Cancel)
			end
			if rightHeld and rightInput then
				env.poke(rightInput, "UserInputState", states.Cancel)
			end
			if middleHeld and middleInput then
				env.poke(middleInput, "UserInputState", states.Cancel)
			end
			if second then
				env.poke(assert(second).object, "UserInputState", states.Cancel)
			end
			held, rightHeld, middleHeld = false, false, false
			pressed, hovered, pressedButton, rightPressed = {}, {}, nil, {}
			first, firstReach, second = nil, false, nil
			table.clear(activations)
			table.clear(keyActions)
			table.clear(deviceHeld)
			table.clear(reached)
			for _, rate in { wheelRate, deltaRate, pinchRate } do
				rate.x, rate.y, rate.live = 0, 0, false
			end
			for _, object in owned do
				if env.isAlive(object) then
					env.releaseObject(object)
				end
			end
			table.clear(owned)
			movement, buttonInput, rightInput, triggerClick = nil, nil, nil, nil
			middleInput = nil
		end,
	}
	return {
		key = driver.key,
		pointer = driver.pointer,
		text = driver.text,
		move = driver.move,
		wheel = driver.wheel,
		touch = driver.touch,
		gamepad = driver.gamepad,
		stick = driver.stick,
		trigger = driver.trigger,
		close = driver.close,
		connectGamepad = connectGamepad,
		disconnectGamepad = disconnectGamepad,
		secondFinger = function(value: Finger)
			secondFinger(finger(value))
		end,
		device = function(): Device
			return Inputs.device(driver)
		end,
	}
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
