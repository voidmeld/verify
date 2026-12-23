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

type Instance = Environment.Instance
type Position = { X: number, Y: number }
type BoundAction = Actions.BoundAction
type Drag = { detector: Instance, origin: Position }
type Activation = { released: number, count: number }
type Rate = { code: string, kind: string, known: { [string]: boolean }?, x: number, y: number, live: boolean }
type Contact = { at: Position, object: Instance, reach: boolean }
type Contacting = { at: Position, controller: Touch.Controller, reach: boolean }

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

local Parse, MODIFIERS, codeName = Inputs.parse, Actions.modifiers, Actions.codeName
local FULL_DEFLECTION, PRESSED_THRESHOLD, RELEASED_THRESHOLD = 0.999, 0.5, 0.2
local WEAK_K = { __mode = "ks" }
local GESTURES = { "TouchPan", "TouchPinch", "TouchRotate", "TouchSwipe", "TouchTap" }
local DRAG_LIMITS = { "MinDragTranslation", "MaxDragTranslation" }
local COMPOSITE_DIRS = { "Up", "Down", "Left", "Right" }
local BUTTON_ORDER: { Inputs.Button } = { "left", "right", "middle" }
local BOOL_ONLY, POSITION_ONLY = { Bool = true }, { ViewportPosition = true }
local TOUCH_KINDS = { ViewportPosition = true, Bool = true }
local ANALOG: { [string]: boolean }, DIR2D_ONLY: { [string]: boolean } = { Direction1D = true }, { Direction2D = true }
local NO_TOUCH: Position = { X = -1, Y = -1 }
local MODIFIER_KEYS: { [string]: { string } } = {
	Shift = { "LeftShift", "RightShift" },
	Ctrl = { "LeftControl", "RightControl" },
	Alt = { "LeftAlt", "RightAlt" },
	Meta = { "LeftMeta", "RightMeta", "LeftSuper", "RightSuper" },
}
local DIRECTIONS: { [string]: { x: number, y: number, name: string } } = {
	Up = { x = 0, y = -1, name = "Up" },
	Down = { x = 0, y = 1, name = "Down" },
	Left = { x = -1, y = 0, name = "Left" },
	Right = { x = 1, y = 0, name = "Right" },
}
local LETTERS: { [string]: string } = { W = "Up", A = "Left", S = "Down", D = "Right" }
local NAV_KEYS: { [string]: boolean } = { Return = true, Escape = true }
local TOUCH_PHASES: { [string]: Inputs.Phase } = { Begin = "begin", Change = "move", End = "end" }

local function directionOf(code: string): { x: number, y: number, name: string }?
	return DIRECTIONS[code] or DIRECTIONS[LETTERS[code] or ""]
end
local function button(o: Instance): boolean
	return o:IsA "GuiButton" or o:IsA "TextButton" or o:IsA "ImageButton"
end
local function distance(a: Position, b: Position): number
	return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2)
end
local function toSet(list: { Instance }): { [Instance]: boolean }
	local set: { [Instance]: boolean } = {}
	for _, item in list do
		set[item] = true
	end
	return set
end
local function finger(value: unknown): Finger
	local r = Inputs.fields(value)
	assert(type(r.x) == "number" and math.abs(r.x) < math.huge, "invalid finger x")
	assert(type(r.y) == "number" and math.abs(r.y) < math.huge, "invalid finger y")
	assert(type(r.down) == "boolean", "invalid finger state")
	return { x = r.x, y = r.y, down = r.down }
end

local function simulated(env: Environment.Environment, options: SimulatedOptions): Simulated
	local gui, service, layout, library, activationWindow =
		options.playerGui, options.inputService, options.layout, options.library, options.activationWindowSeconds
	assert(gui:IsA "BasePlayerGui", "simulated pointer requires a BasePlayerGui")
	assert(service:IsA "UserInputService", "simulated pointer requires UserInputService")
	assert(
		type(activationWindow) == "number" and activationWindow > 0 and activationWindow < math.huge,
		"simulated pointer requires a finite positive activationWindowSeconds"
	)
	local prop, poke, fire, pub, alive, meth = env.propertyOf, env.poke, env.fire, env.publish, env.isAlive, env.method
	local vec2, vec3 = library.Vector2.new, library.Vector3.new
	local inputTypes, states = library.Enum.UserInputType, library.Enum.UserInputState
	local middleType, none, unknownKey =
		inputTypes:FromName "MouseButton3", library.Enum.KeyCode.None, library.Enum.KeyCode:FromName "Unknown"
	local closed = false
	local position: Position, hoverPosition: Position, buttonPosition: Position =
		{ X = 0, Y = 0 }, { X = 0, Y = 0 }, { X = 0, Y = 0 }
	local hovered: { Instance } = {}
	local buttonHeld: { [Inputs.Button]: boolean } = { left = false, right = false, middle = false }
	local buttonInputs: { [Inputs.Button]: Instance? } = {}
	local buttonPressed: { [Inputs.Button]: { Instance } } = { left = {}, right = {}, middle = {} }
	local buttonTarget: { [Inputs.Button]: Instance? } = {}
	local pressedText: Instance?, textAnchor: number?, dragging: Drag? = nil, nil, nil
	local activations: { [Instance]: Activation } = setmetatable({}, WEAK_K)
	local owned: { Environment.Object }, registrations: { () -> () } = {}, {}
	local movement: Instance?, lastInput: unknown = nil, inputTypes.MouseMovement
	local function install<O, A..., R...>(object: O, name: string, handler: (O, A...) -> R...)
		registrations[#registrations + 1] = env.fakeOn(object, name, handler)
	end
	local function unsupported(reason: string): never
		error("unsupported_simulated_input: " .. reason, 0)
	end
	local function reject(bad: boolean, reason: string)
		if bad then
			unsupported(reason)
		end
	end
	local function ensureOpen()
		assert(not closed, "input is closed")
	end
	local function inputChanged(kind: unknown)
		if lastInput ~= kind then
			lastInput = kind
			if service.LastInputTypeChanged ~= nil then
				fire(service, "LastInputTypeChanged", kind)
			end
		end
	end
	local function read(object: Instance, property: string): unknown
		return if options.read then options.read(object, property) else object[property]
	end
	local function guiServiceOf(): Instance?
		return (gui:FindFirstAncestorWhichIsA "DataModel" or gui):FindFirstChildOfClass "GuiService"
	end
	local function selectedOf(): (Instance?, Instance?)
		local gs = guiServiceOf()
		local sel = if gs then prop(gs, "SelectedObject") else nil
		return gs, if gs and Environment.isInstance(sel) then Environment.assertInstance(sel) else nil
	end
	local function interactable(object: Instance): boolean
		local cur: Instance? = object
		while cur and cur ~= gui do
			if cur:IsA "GuiObject" and read(cur, "Interactable") == false then
				return false
			end
			cur = cur.Parent
		end
		return true
	end
	local stated: { [Instance]: boolean } = {}
	local hasStates, guiStates = pcall(function(): unknown
		return library.Enum.GuiState
	end)
	local function setState(object: Instance, name: string)
		local member = library.Enum.GuiState:FromName(name)
		if prop(object, "GuiState") ~= member then
			poke(object, "GuiState", member)
		end
	end
	local function refreshStates()
		if not hasStates or guiStates == nil then
			return
		end
		local wanted: { [Instance]: string } = {}
		for _, o in hovered do
			wanted[o] = if o:IsA "GuiObject" then "Hover" else nil
		end
		if buttonHeld.left then
			for _, o in buttonPressed.left do
				wanted[o] = if wanted[o] then "Press" else nil
			end
		end
		for o in stated do
			if wanted[o] == nil and alive(o) then
				setState(o, if interactable(o) then "Idle" else "NonInteractable")
			end
		end
		table.clear(stated)
		for o, name in wanted do
			setState(o, name)
			stated[o] = true
		end
	end
	local reached: { [string]: true } = {}
	local bindings = Actions.attach(env, gui, reached, none, unknownKey, unsupported)
	local function hits(at: Position, source: "movement" | "button"): { Instance }
		ensureOpen()
		if options.read == nil then
			local function validate(o: Instance)
				reject(o:IsA "StyleLink", "StyleLink without effective input properties")
				for _, c in o:GetChildren() do
					validate(c)
				end
			end
			validate(gui)
		end
		bindings.validate(source)
		layout.step()
		local inset, result: { Instance } = options.inset(), {}
		for _, o in layout.objectsAtPosition(gui, at.X - inset.X, at.Y - inset.Y) do
			result[#result + 1] = if interactable(o) then o else nil
		end
		return result
	end
	local function reachable(objects: { Instance }): { Instance }
		local result: { Instance }, screen: Instance?, sunk = {}, nil, false
		for _, o in objects do
			local owner = o:FindFirstAncestorWhichIsA "LayerCollector"
			if owner ~= screen then
				if sunk then
					break
				end
				screen = owner
			end
			result[#result + 1] = o
			sunk = sunk or read(o, "Active") == true
		end
		return result
	end
	local function recipients(objects: { Instance }): ({ Instance }, Instance?)
		local result: { Instance } = {}
		for _, o in reachable(objects) do
			result[#result + 1] = o
			if button(o) then
				return result, o
			end
		end
		return result, nil
	end
	local function touched(objects: { Instance }): Touch.Targets
		local hov, received: { Instance }, firstBtn: Instance?, sunk = reachable(objects), {}, nil, false
		for _, o in hov do
			if not sunk then
				received[#received + 1] = o
				sunk = read(o, "Active") == true
			end
			firstBtn = if firstBtn == nil and button(o) then o else firstBtn
		end
		return { objects = objects, hovered = hov, received = received, button = firstBtn, sunk = sunk }
	end
	local function processed(objects: { Instance }, isButton: boolean): boolean
		for _, o in objects do
			if read(o, "Active") == true or isButton and button(o) then
				return true
			end
		end
		return false
	end
	local function consumes(targets: { Instance }): boolean
		for _, o in targets do
			if button(o) or o:IsA "TextBox" or read(o, "Active") == true then
				return true
			end
		end
		return false
	end
	local function scrolling(objects: { Instance }): boolean
		for _, o in objects do
			if o:IsA "ScrollingFrame" or o:FindFirstAncestorWhichIsA "ScrollingFrame" ~= nil then
				return true
			end
		end
		return false
	end
	local heldKeys: { [string]: true }, deviceHeld: { [string]: { BoundAction } } = {}, {}
	local function fireAll(entries: { BoundAction }, value: unknown)
		for _, e in entries do
			if alive(e.action) then
				meth(e.action, "Fire")(e.action, value)
			end
		end
	end
	local function forEachSink(entries: { BoundAction }, fn: (BoundAction) -> ())
		local sunk: number? = nil
		for _, e in entries do
			local p = Values.number(prop(e.context, "Priority"))
			if sunk and p < sunk then
				break
			end
			fn(e)
			sunk = if prop(e.context, "Sink") == true then p else sunk
		end
	end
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
		reject(keys == nil, "ModifierKey " .. name)
		for _, k in assert(keys) do
			if heldKeys[k] then
				return true
			end
		end
		return false
	end)
	local function input(kind: unknown): Instance
		local o = env.createEngineInstance "InputObject"
		owned[#owned + 1] = o
		poke(o, "UserInputType", kind)
		poke(o, "UserInputState", states.Change)
		poke(o, "KeyCode", none)
		poke(o, "Position", library.Vector3.zero)
		poke(o, "Delta", library.Vector3.zero)
		return o
	end
	local function update(o: Instance, at: Position, state: unknown)
		local inset = options.inset()
		poke(o, "Position", vec3(at.X - inset.X, at.Y - inset.Y, 0))
		poke(o, "UserInputState", state)
	end
	local function gui2d(at: Position): unknown
		local inset = options.inset()
		return vec2(at.X - inset.X, at.Y - inset.Y)
	end
	local function detectorFor(targets: { Instance }): Instance?
		for _, target in targets do
			for _, child in target:GetChildren() do
				if child:IsA "UIDragDetector" and read(child, "Enabled") ~= false then
					local rs = tostring(read(child, "ResponseStyle"))
					reject(
						rs ~= "Enum.UIDragDetectorResponseStyle.CustomOffset",
						"UIDragDetector response other than CustomOffset"
					)
					local style = tostring(read(child, "DragStyle"))
					if style == "Enum.UIDragDetectorDragStyle.TranslateLine" then
						local axis = Values.vector(read(child, "DragAxis"))
						reject(
							axis.X == 0 and axis.Y == 0 or read(child, "ReferenceUIInstance") ~= nil,
							"UIDragDetector line axis or reference"
						)
						local anc: Instance? = target
						while anc and anc ~= gui do
							local scale = anc:FindFirstChildWhichIsA "UIScale"
							local bad = anc:IsA "GuiObject" and read(anc, "Rotation") ~= 0
								or scale ~= nil and read(scale, "Scale") ~= 1
							reject(bad, "UIDragDetector transformed line axis")
							anc = anc.Parent
						end
					else
						reject(
							style ~= "Enum.UIDragDetectorDragStyle.TranslatePlane",
							"UIDragDetector drag style other than translation"
						)
					end
					for _, limit in DRAG_LIMITS do
						local v = Values.dimensions(read(child, limit))
						reject(
							v.X.Scale ~= 0 or v.X.Offset ~= 0 or v.Y.Scale ~= 0 or v.Y.Offset ~= 0,
							"UIDragDetector drag translation limits"
						)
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
			local d = (x * axis.X + y * axis.Y) / (axis.X * axis.X + axis.Y * axis.Y)
			x, y = axis.X * d, axis.Y * d
		end
		return library.UDim2.fromOffset(x, y)
	end
	local function dragTo(at: Position, signal: string)
		local active = dragging
		if active and alive(active.detector) then
			poke(
				active.detector,
				"DragUDim2",
				dragOffset(active.detector, at.X - active.origin.X, at.Y - active.origin.Y)
			)
			fire(active.detector, signal, gui2d(at))
		end
	end
	local function move(at: Position, objects: { Instance })
		local object = movement or input(inputTypes.MouseMovement)
		movement = object
		update(object, at, states.Change)
		position, hoverPosition = at, at
		local before = hovered
		hovered = objects
		local beforeSet, objectSet = toSet(before), toSet(objects)
		for _, t in objects do
			fire(t, "MouseMoved", at.X, at.Y)
		end
		for _, t in objects do
			if beforeSet[t] then
				fire(t, "InputChanged", object)
			end
		end
		for _, prev in before do
			if alive(prev) and not objectSet[prev] then
				fire(prev, "MouseLeave", at.X, at.Y)
				fire(prev, "InputEnded", object)
			end
		end
		for _, t in objects do
			if not beforeSet[t] then
				fire(t, "MouseEnter", at.X, at.Y)
				fire(t, "InputBegan", object)
			end
		end
		inputChanged(inputTypes.MouseMovement)
		fire(service, "InputChanged", object, processed(objects, false))
		fireAll(bindings.device("MousePosition", "ViewportPosition", POSITION_ONLY), vec2(at.X, at.Y))
		if buttonHeld.left and dragging then
			dragTo(at, "DragContinue")
		end
		refreshStates()
	end
	local editor = Text.attach(env, gui, service, read, button, options.inset, unsupported)
	local function admit(name: Inputs.Button, at: Position, down: boolean, state: { [Inputs.Button]: boolean })
		local objects = hits(at, "button")
		local targets, targetButton = recipients(objects)
		assert(down ~= state[name], "VirtualInput::SendMouseButton: duplicate button state.")
		reject(name == "middle" and down and #objects > 0, "middle mouse button pressed on a GuiObject")
		reject(
			name == "right" and down and targetButton == nil and #targets > 0,
			"right mouse button pressed on a GuiObject other than a button"
		)
		if name == "left" and down then
			detectorFor(targets)
		end
		reject(
			name ~= "middle" and (name == "left" and state.right or name == "right" and state.left),
			"simultaneous left and right mouse buttons"
		)
		reject(
			name ~= "middle" and state.middle or name == "middle" and (state.left or state.right),
			"simultaneous mouse buttons"
		)
	end
	local function sendButton(name: Inputs.Button, at: Position, down: boolean)
		local objects = hits(at, "button")
		local kind = if name == "left"
			then inputTypes.MouseButton1
			elseif name == "right" then inputTypes.MouseButton2
			else middleType
		local object = buttonInputs[name] or input(kind)
		buttonInputs[name] = object
		update(object, at, if down then states.Begin else states.End)
		if name == "left" then
			poke(object, "Delta", vec3(at.X - buttonPosition.X, at.Y - buttonPosition.Y, 0))
			buttonPosition = at
		end
		inputChanged(kind)
		buttonHeld[name] = down
		if name == "middle" then
			fire(service, if down then "InputBegan" else "InputEnded", object, processed(objects, true))
			if down then
				pressDevice("MouseMiddleButton", BOOL_ONLY)
			else
				releaseDevice "MouseMiddleButton"
			end
			return
		end
		local targets, targetButton = recipients(objects)
		local isLeft = name == "left"
		local devName = if isLeft then "MouseLeftButton" else "MouseRightButton"
		if down then
			buttonPressed[name], buttonTarget[name] = targets, targetButton
			if isLeft then
				local det = detectorFor(targets)
				if det then
					dragging = { detector = det, origin = at }
					poke(det, "DragUDim2", library.UDim2.fromOffset(0, 0))
					fire(det, "DragStart", gui2d(at))
					if targetButton and det.Parent == targetButton then
						buttonTarget.left, targetButton = nil, nil
					end
				end
			end
			if targetButton then
				fire(targetButton, if isLeft then "MouseButton1Down" else "MouseButton2Down", at.X, at.Y)
				if isLeft then
					bindings.pressButton(targetButton, true)
				end
			end
			if isLeft then
				local clicked = editor.target(reachable(objects))
				local cursor = if clicked and read(clicked, "TextEditable") ~= false
					then editor.cursor(clicked, at)
					else nil
				editor.focus(clicked, object, true)
				pressedText, textAnchor = clicked, cursor
				if clicked and cursor then
					poke(clicked, "CursorPosition", cursor)
					poke(clicked, "SelectionStart", cursor)
				end
			end
			for _, t in targets do
				fire(t, "InputBegan", object)
			end
			fire(service, "InputBegan", object, processed(targets, true))
			if not consumes(targets) then
				pressDevice(devName, BOOL_ONLY)
			end
		else
			local orig = buttonTarget[name]
			if isLeft then
				local box, anchor = pressedText, textAnchor
				pressedText, textAnchor = nil, nil
				if box and anchor and alive(box) and editor.focused() == box and box.SelectionStart == anchor then
					poke(box, "SelectionStart", -1)
				end
				local dragged = dragging
				if dragged then
					dragTo(at, "DragEnd")
					dragging = nil
				end
				if orig and alive(orig) then
					bindings.pressButton(orig, false)
				end
				local clicked = orig ~= nil and alive(orig) and orig == targetButton
				if orig and clicked then
					fire(orig, "MouseButton1Click")
				end
				if
					targetButton
					and alive(targetButton)
					and not (dragged and dragged.detector.Parent == targetButton)
				then
					fire(targetButton, "MouseButton1Up", at.X, at.Y)
				end
				if orig and clicked and alive(orig) and read(orig, "Active") == true then
					local prev, released = activations[orig], env.now()
					local count = if prev and released - prev.released < activationWindow then prev.count + 1 else 0
					activations[orig] = { released = released, count = count }
					fire(orig, "Activated", object, count)
				end
			elseif orig and alive(orig) and orig == targetButton then
				fire(orig, "MouseButton2Click")
				fire(orig, "MouseButton2Up", at.X, at.Y)
			end
			for _, t in buttonPressed[name] do
				if alive(t) then
					fire(t, "InputEnded", object)
				end
			end
			buttonPressed[name], buttonTarget[name] = {}, nil
			fire(service, "InputEnded", object, processed(targets, true))
			releaseDevice(devName)
		end
		if isLeft then
			refreshStates()
		end
	end
	local heldInputs: { [string]: Instance }, keyActions: { [string]: { BoundAction } }, selectionRepeats: { [string]: {} } =
		{}, {}, {}
	local function deliverComposite(code: string)
		local found: { BoundAction }, seen: { [Instance]: boolean } = {}, {}
		for _, p in COMPOSITE_DIRS do
			for _, e in bindings.bound(code, "Direction2D", p) do
				if not seen[e.action] then
					seen[e.action], found[#found + 1] = true, e
				end
			end
		end
		table.sort(found, function(l, r)
			return Values.number(prop(l.context, "Priority")) > Values.number(prop(r.context, "Priority"))
		end)
		forEachSink(found, function(e)
			local x, y = 0, 0
			for _, b in e.action:GetChildren() do
				if not b:IsA "InputBinding" then
					continue
				end
				local mods = true
				for _, p in MODIFIERS do
					local k = prop(b, p)
					mods = if k ~= nil
							and k ~= none
							and k ~= unknownKey
							and not reached[codeName(k)]
						then false
						else mods
				end
				if mods then
					local sc = Values.vector(prop(b, "Vector2Scale"))
					local r, l, u, d =
						if reached[codeName(prop(b, "Right"))] then 1 else 0,
						if reached[codeName(prop(b, "Left"))] then 1 else 0,
						if reached[codeName(prop(b, "Up"))] then 1 else 0,
						if reached[codeName(prop(b, "Down"))] then 1 else 0
					local dx, dy = (r - l) * sc.X, (u - d) * sc.Y
					local mag = math.sqrt(dx * dx + dy * dy)
					if prop(b, "ClampMagnitudeToOne") == true and mag > 1 then
						dx, dy = dx / mag, dy / mag
					end
					x, y = x + dx, y + dy
				end
			end
			meth(e.action, "Fire")(e.action, vec2(x, y))
		end)
	end
	local function deliverActions(code: string, down: boolean)
		reached[code] = if down then true else nil
		deliverComposite(code)
		if not down then
			for key, actions in keyActions do
				for _, e in actions do
					if
						key ~= code
						and alive(e.binding)
						and codeName(prop(e.binding, "PrimaryModifier")) ~= code
						and codeName(prop(e.binding, "SecondaryModifier")) ~= code
					then
						continue
					end
					if alive(e.action) then
						meth(e.action, "Fire")(e.action, false)
					end
				end
			end
			keyActions[code] = nil
			return
		end
		local actions: { BoundAction } = {}
		keyActions[code] = actions
		forEachSink(bindings.bound(code, nil, nil, if Controls.TRIGGERS[code] then ANALOG else nil), function(e)
			meth(e.action, "Fire")(e.action, down)
			actions[#actions + 1] = e
		end)
	end
	local function releaseReached(code: string)
		if reached[code] then
			deliverActions(code, false)
		end
	end
	local function deliverAxis(code: string, object: Instance)
		local pos = VectorTypes.expect3(prop(object, "Position"), 1)
		forEachSink(bindings.bound(code, "Direction2D"), function(e)
			local mag = math.sqrt(pos.X * pos.X + pos.Y * pos.Y)
			reject(
				mag > 0 and mag < FULL_DEFLECTION,
				code
					.. " held part way on a bound InputAction; how InputBinding.Deadzone shapes the value is not measured"
			)
			local vs, uniform = prop(e.binding, "Vector2Scale"), prop(e.binding, "Scale")
			local v, s =
				if vs == nil then { X = 1, Y = 1 } else Values.vector(vs),
				if type(uniform) == "number" then uniform else 1
			meth(e.action, "Fire")(e.action, vec2(pos.X * v.X * s, pos.Y * v.Y * s))
		end)
	end
	local triggerConsumed: { [string]: boolean } = {}
	local function settleTrigger(code: string, value: number)
		if value == 0 then
			triggerConsumed[code] = nil
			releaseReached(code)
		elseif not triggerConsumed[code] then
			local down: boolean? = nil
			for _, e in bindings.bound(code, nil, nil, ANALOG) do
				local pressAt = Values.number(prop(e.binding, "PressedThreshold"))
				local releaseAt = math.min(Values.number(prop(e.binding, "ReleasedThreshold")), pressAt)
				local wanted = if reached[code] then value >= releaseAt else value > pressAt
				reject(down ~= nil and down ~= wanted, code .. " value between the thresholds of two bindings")
				down = wanted
			end
			down = if down ~= nil
				then down
				elseif reached[code] then value >= RELEASED_THRESHOLD
				else value > PRESSED_THRESHOLD
			if down and not reached[code] then
				deliverActions(code, true)
			elseif not down then
				releaseReached(code)
			end
		end
		local analog = bindings.device(code, "Direction1D")
		if #analog > 0 and (value == 0 or not triggerConsumed[code]) then
			reject(
				value > 0 and value < 1,
				code
					.. " held part way on a Direction1D InputAction; how InputBinding.Deadzone shapes the value is not measured"
			)
			for _, e in analog do
				meth(e.action, "Fire")(e.action, value * Values.number(prop(e.binding, "Scale")))
			end
		end
	end
	local navigation = Navigation.attach(env, gui, read)
	local selectionService = guiServiceOf()
	if selectionService then
		install(selectionService, "Select", function(self: Instance, scope: Instance)
			ensureOpen()
			assert(scope == gui or scope:IsDescendantOf(gui), "selection parent must belong to this PlayerGui")
			layout.step()
			navigation.selectIn(self, scope)
		end)
	end
	local function selectNext(gs: Instance, from: Instance, dir: { x: number, y: number, name: string })
		local nextTarget = navigation.navigate(from, dir)
		if nextTarget then
			pub(gs, "SelectedObject", nextTarget)
		end
	end
	local function accept(selected: Instance, object: Instance)
		if interactable(selected) then
			if button(selected) then
				fire(selected, "Activated", object, 1)
			elseif selected:IsA "TextBox" and read(selected, "TextEditable") ~= false then
				meth(selected, "CaptureFocus")(selected)
			end
		end
	end
	local function repeatSelection(code: string, token: {})
		if closed or selectionRepeats[code] ~= token then
			return
		end
		local gs, sel = selectedOf()
		if gs and sel and not editor.focused() then
			selectNext(gs, sel, assert(directionOf(code)))
		end
		env.scheduler.delay(0.12, repeatSelection, code, token)
	end
	local controllerPress: Instance?, triggerPress: Instance?, triggerBegan: Instance?, triggerClick: Instance? =
		nil, nil, nil, nil
	local function endTrigger()
		local began, click = triggerBegan, triggerClick
		triggerBegan = nil
		if began and click and alive(began) then
			poke(click, "UserInputState", states.End)
			fire(began, "InputEnded", click)
		end
	end
	local stickDirection: string?, controllerActive = nil, options.virtualController == true
	local gamepad = Gamepad.create(env, library, input, function(event, object)
		local code = codeName(prop(object, "KeyCode"))
		local dir = code:match "^DPad(.+)$"
		if event == "InputEnded" then
			if dir then
				selectionRepeats[dir] = nil
			elseif code == "Thumbstick1" then
				stickDirection = nil
			end
		end
		inputChanged(inputTypes.Gamepad1)
		if prop(service, "PreferredInput") ~= library.Enum.PreferredInput.Gamepad then
			poke(service, "PreferredInput", library.Enum.PreferredInput.Gamepad)
		end
		local gs, target = selectedOf()
		if gs and target then
			if code == "Thumbstick1" then
				local pos = VectorTypes.expect3(prop(object, "Position"), 1)
				reject(pos.X ~= 0 and pos.Y ~= 0, "virtual controller diagonal thumbstick selection")
				local tilt = math.abs(pos.X + pos.Y)
				reject(tilt > 0 and tilt < 1, "thumbstick selection with the stick held part way")
				local cur = if pos.X > 0
					then "Right"
					elseif pos.X < 0 then "Left"
					elseif pos.Y > 0 then "Up"
					elseif pos.Y < 0 then "Down"
					else nil
				if cur and cur ~= stickDirection then
					selectNext(gs, target, DIRECTIONS[cur])
				end
				stickDirection = cur
				fire(service, event, object, true)
				return
			end
			local consumed = true
			if dir and DIRECTIONS[dir] then
				if event == "InputBegan" then
					selectNext(gs, target, DIRECTIONS[dir])
					local token = {}
					selectionRepeats[dir] = token
					env.scheduler.delay(0.5, repeatSelection, dir, token)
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
						poke(click, "UserInputState", states.Begin)
						fire(target, "InputBegan", click)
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
						poke(click, "UserInputState", states.End)
						fire(target, "MouseButton1Click")
						fire(target, "Activated", click, 0)
						fire(target, "InputEnded", click)
					end
					endTrigger()
					triggerPress = nil
				end
			else
				consumed = false
			end
			if consumed then
				fire(service, event, object, true)
				if event == "InputBegan" and Controls.TRIGGERS[code] then
					triggerConsumed[code] = true
				elseif event == "InputEnded" then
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
		fire(service, event, object, false)
		if code == "Thumbstick1" or code == "Thumbstick2" then
			deliverAxis(code, object)
		elseif not Controls.TRIGGERS[code] then
			if event == "InputBegan" then
				deliverActions(code, true)
			elseif event == "InputEnded" then
				releaseReached(code)
			end
		end
	end, settleTrigger)
	local function requireGamepad()
		ensureOpen()
		reject(
			not controllerActive and prop(service, "GamepadEnabled") ~= true,
			"controller input without a connected controller; call connectGamepad or use a controller device profile"
		)
	end
	local function playerList(): boolean
		local root = gui:FindFirstAncestorWhichIsA "DataModel"
		local starter = if root then root:FindFirstChildOfClass "StarterGui" else nil
		if starter == nil or type(starter.GetCoreGuiEnabled) ~= "function" then
			return true
		end
		local ok, enabled = pcall(meth(starter, "GetCoreGuiEnabled"), starter, library.Enum.CoreGuiType.PlayerList)
		if not ok then
			if
				tostring(enabled):find(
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
		local code, down = value.code, value.down
		local member = library.Enum.KeyCode:FromName(code)
		reject(member == nil, "unknown KeyCode " .. code)
		local object = input(inputTypes.Keyboard)
		poke(object, "KeyCode", member)
		poke(object, "UserInputState", if down then states.Begin else states.End)
		inputChanged(inputTypes.Keyboard)
		local box = editor.focused()
		heldKeys[code], heldInputs[code] = if down then true else nil, if down then object else nil
		selectionRepeats[code] = if down then selectionRepeats[code] else nil
		local ev = if down then "InputBegan" else "InputEnded"
		if box then
			if down and code == "Backspace" and read(box, "TextEditable") ~= false then
				local current = tostring(box.Text)
				local s, f = editor.range(box, current)
				s = if s == f and s > 1 then utf8.offset(current, -1, s) or 1 else s
				if s ~= f then
					box.Text = current:sub(1, s - 1) .. current:sub(f)
					poke(box, "CursorPosition", s)
					poke(box, "SelectionStart", -1)
				end
			elseif down and code == "Return" then
				reject(
					(heldKeys.LeftShift or heldKeys.RightShift) ~= nil and box.MultiLine == true,
					"Shift+Return in a multiline TextBox"
				)
				if box.MultiLine == true then
					editor.deliver "\n"
				else
					meth(box, "ReleaseFocus")(box, true, object)
				end
			end
			fire(service, ev, object, true)
			if not down then
				releaseReached(code)
			end
			return
		end
		local gs, sel = selectedOf()
		local dir = directionOf(code)
		if gs and sel and (dir or NAV_KEYS[code]) then
			if down and dir and selectionRepeats[code] == nil then
				local token = {}
				selectionRepeats[code] = token
				env.scheduler.delay(0.5, repeatSelection, code, token)
			end
			if down and dir then
				selectNext(gs, sel, dir)
			elseif down and code == "Escape" then
				pub(gs, "SelectedObject", nil)
			end
			if code == "Return" and sel:IsA "TextBox" and read(sel, "TextEditable") ~= false then
				if down then
					accept(sel, object)
				end
				fire(service, ev, object, not down and editor.focused() ~= nil)
			else
				fire(service, ev, object, true)
				if down and code == "Return" then
					accept(sel, object)
				end
			end
			if not down then
				releaseReached(code)
			end
			return
		end
		fire(service, ev, object, false)
		if not down then
			releaseReached(code)
		elseif code ~= "Escape" and not (code == "Tab" and playerList()) then
			deliverActions(code, true)
		end
	end
	local function press(name: Inputs.Button, at: Position, down: boolean)
		admit(name, at, down, buttonHeld)
		position = at
		sendButton(name, at, down)
	end
	local queued: { { name: Inputs.Button, at: Position, down: boolean } }, travelled: Position?, waiting =
		{}, nil, false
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
	local prepared, problem = pcall(function()
		movement = input(inputTypes.MouseMovement)
		local preparedButton = input(inputTypes.MouseButton1)
		buttonInputs.left = preparedButton
		poke(preparedButton, "UserInputState", states.End)
	end)
	if not prepared then
		for _, o in owned do
			if alive(o) then
				env.releaseObject(o)
			end
		end
		error(problem, 0)
	end
	local function touchMode(): boolean
		return prop(service, "TouchEnabled") == true and prop(service, "MouseEnabled") == false
	end
	local function touchPoint(at: Position): Position
		local gs = assert(guiServiceOf(), "touch input requires GuiService")
		local area = meth(gs, "GetInsetArea")(gs, library.Enum.ScreenInsets.None)
		assert(Datatypes.typeName(area) == "Rect", "GetInsetArea must return a Rect")
		local min = Values.vector(Names.fields(area).Min)
		return { X = at.X + min.X, Y = at.Y + min.Y }
	end
	local wheelRate: Rate = { code = "MouseWheel", kind = "Direction1D", x = 0, y = 0, live = false }
	local deltaRate: Rate =
		{ code = "TouchDelta", kind = "Direction2D", known = DIR2D_ONLY, x = 0, y = 0, live = false }
	local pinchRate: Rate = { code = "TouchPinch", kind = "Direction1D", known = ANALOG, x = 0, y = 0, live = false }
	local rates = { wheelRate, deltaRate, pinchRate }
	local function flush(rate: Rate, seconds: number)
		local value: unknown
		if rate.x ~= 0 or rate.y ~= 0 then
			value = if rate.kind == "Direction1D" then rate.x / seconds else vec2(rate.x / seconds, rate.y / seconds)
			rate.x, rate.y, rate.live = 0, 0, true
		elseif rate.live then
			value, rate.live = if rate.kind == "Direction1D" then 0 else library.Vector2.zero, false
		else
			return
		end
		fireAll(bindings.device(rate.code, rate.kind, rate.known), value)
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
					inputChanged(inputTypes.MouseWheel)
				end,
				wheel = function(objects, amount)
					if #objects > 0 then
						local targets = recipients(objects)
						for _, o in targets do
							if button(o) or read(o, "Active") == true then
								return
							end
						end
						if scrolling(objects) then
							return
						end
						for _, o in targets do
							reject(
								o:IsA "TextBox" and #bindings.device("MouseWheel", "Direction1D") > 0,
								"MouseWheel InputAction over a TextBox that is not Active"
							)
						end
					end
					wheelRate.x += amount
				end,
			})
		end
		return assert(pointerInput)
	end
	local touchActivations: Touch.Activations = {}
	local function touchObjects(point: Position): { Instance }
		local inset = options.inset()
		return hits({ X = point.X + inset.X, Y = point.Y + inset.Y }, "button")
	end
	local touchOptions: Touch.Options = {
		activations = touchActivations,
		service = service,
		activationWindowSeconds = activationWindow,
		library = library,
		createInput = input,
		targets = function(at)
			return touched(touchObjects(at))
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
			inputChanged(inputTypes.Touch)
		end,
	}
	local touch = Touch.create(env, touchOptions)
	local first: Position?, firstReach, second: Contact? = nil, false, nil
	local contacts: { [number]: Contacting }, contactCount, primaryId: number? = {}, 0, nil
	local function setTouchPos(active: boolean, at: Position)
		fireAll(bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS), vec2(at.X, at.Y))
		if active then
			pressDevice("TouchPosition", TOUCH_KINDS)
		else
			releaseDevice "TouchPosition"
		end
	end
	local function addPinch(bothReach: boolean, delta: number)
		if not bothReach then
			reject(
				#bindings.device("TouchPinch", "Direction1D", pinchRate.known) > 0,
				"TouchPinch with a finger that began on an input-consuming GuiObject"
			)
			return
		end
		pinchRate.x += delta
	end
	local function touchActionsBound(): boolean
		return #bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS) > 0
			or #bindings.device("TouchPosition", "Bool", TOUCH_KINDS) > 0
			or #bindings.device("TouchPinch", "Direction1D", pinchRate.known) > 0
			or #bindings.device("TouchDelta", "Direction2D", deltaRate.known) > 0
	end
	local function contactMoved(moving: Position, before: Position, after: Position, reach: boolean)
		if contactCount == 1 and (firstReach or reach) then
			addPinch(firstReach and reach, distance(after, moving) - distance(before, moving))
		end
	end
	local function touchMoved(at: Position)
		position = at
		local prev = first
		touch.move(touchPoint(at))
		if prev == nil or prev.X == at.X and prev.Y == at.Y then
			return
		end
		first = at
		if contactCount > 0 then
			for _, c in contacts do
				contactMoved(c.at, prev, at, c.reach)
			end
		elseif second then
			addPinch(firstReach and second.reach, distance(at, second.at) - distance(prev, second.at))
		elseif firstReach then
			fireAll(bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS), vec2(at.X, at.Y))
			deltaRate.x, deltaRate.y = deltaRate.x + at.X - prev.X, deltaRate.y + at.Y - prev.Y
		end
	end
	local function touchPressed(at: Position, down: boolean)
		local point = touchPoint(at)
		if not down then
			reject(second ~= nil, "lifting the first touch while a second touch is down")
			touch.press(point, false)
			if firstReach then
				setTouchPos(false, NO_TOUCH)
			end
			first, firstReach = nil, false
			return
		end
		local objects = touchObjects(point)
		touch.press(point, true)
		first, firstReach = at, not consumes((recipients(objects))) and not scrolling(objects)
		if firstReach then
			setTouchPos(true, at)
		end
	end
	local function beginContact(id: number, at: Position)
		reject(second ~= nil, "touch ids together with secondFinger")
		for _, name in GESTURES do
			reject(
				env.connectionsOf(env.event(service, name)) > 0,
				"a " .. name .. " listener during a touch with several fingers"
			)
		end
		local point = touchPoint(at)
		local objects = touchObjects(point)
		if touchActionsBound() then
			reject(
				primaryId == nil or contactCount > 0,
				"touch InputActions with more than two fingers or after the first finger lifted"
			)
			reject(
				#bindings.device("TouchDelta", "Direction2D", deltaRate.known) > 0,
				"TouchDelta during a two-finger touch"
			)
			reject(not firstReach or #objects > 0, "touch InputActions when either finger begins on a GuiObject")
		end
		local controller = Touch.create(env, touchOptions)
		controller.press(point, true)
		local frameSet = toSet(touch.scrolls())
		for _, c in contacts do
			for _, frame in c.controller.scrolls() do
				frameSet[frame] = true
			end
		end
		for _, frame in controller.scrolls() do
			reject(frameSet[frame] == true, "two fingers in one ScrollingFrame")
		end
		contacts[id], contactCount = { at = at, controller = controller, reach = #objects == 0 }, contactCount + 1
		if contactCount == 1 and primaryId ~= nil and firstReach then
			setTouchPos(false, NO_TOUCH)
		end
	end
	local function touchFinger(value: Touch)
		ensureOpen()
		reject(not touchMode(), "a touch outside touch mode")
		local at, contact = { X = value.x, Y = value.y }, contacts[value.id]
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
		elseif not known then
			error(("touch %d is not down"):format(value.id), 0)
		end
		if contact == nil then
			touchMoved(at)
			if value.phase == "end" then
				reject(contactCount > 0 and touchActionsBound(), "lifting the first touch while a second touch is down")
				firstReach = if contactCount > 0 then false else firstReach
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
			contacts[value.id], contactCount = nil, contactCount - 1
			if contactCount == 0 and first and firstReach then
				setTouchPos(true, first)
			end
		end
	end
	local function secondFinger(value: Finger)
		ensureOpen()
		reject(contactCount > 0, "secondFinger together with touch ids")
		reject(not touchMode(), "a second finger outside touch mode")
		reject(first == nil, "a second finger without a first touch")
		local primary, at = assert(first), { X = value.x, Y = value.y }
		local point = touchPoint(at)
		local objects = touchObjects(point)
		local gp, other = touched(objects).sunk, second
		if other == nil then
			reject(not value.down, "lifting an absent second finger")
			reject(
				#bindings.device("TouchDelta", "Direction2D", deltaRate.known) > 0,
				"TouchDelta during a two-finger touch"
			)
			reject(
				(not firstReach or #objects > 0) and touchActionsBound(),
				"a second finger with a touch that began on a GuiObject"
			)
			local o = input(inputTypes.Touch)
			poke(o, "Position", vec3(point.X, point.Y, 0))
			poke(o, "UserInputState", states.Begin)
			second = { at = at, object = o, reach = #objects == 0 }
			inputChanged(inputTypes.Touch)
			fire(service, "InputBegan", o, gp)
			fire(service, "TouchStarted", o, gp)
			if firstReach then
				setTouchPos(false, NO_TOUCH)
			end
			return
		end
		local o = other.object
		if at.X ~= other.at.X or at.Y ~= other.at.Y then
			local before, origin = distance(primary, other.at), touchPoint(other.at)
			poke(o, "Delta", vec3(point.X - origin.X, point.Y - origin.Y, 0))
			poke(o, "Position", vec3(point.X, point.Y, 0))
			poke(o, "UserInputState", states.Change)
			other.at = at
			fire(service, "InputChanged", o, gp)
			fire(service, "TouchMoved", o, gp)
			addPinch(firstReach and other.reach, distance(primary, at) - before)
		end
		if value.down then
			return
		end
		poke(o, "Delta", library.Vector3.zero)
		poke(o, "UserInputState", states.End)
		second = nil
		fire(service, "InputEnded", o, gp)
		fire(service, "TouchEnded", o, gp)
		if firstReach then
			setTouchPos(true, assert(first))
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
	local function sendTextLater(value: string)
		ensureOpen()
		env.scheduler.arrive(function()
			if not closed then
				editor.deliver(value)
			end
		end)
	end
	install(service, "CreateVirtualInput", function(): Environment.Object
		ensureOpen()
		local device = env.createEngineObject "VirtualInput"
		owned[#owned + 1] = device
		install(device, "SendPointerAction", function(_self: Environment.Object, at: Position, action: unknown)
			ensureOpen()
			pointerController().send(at, Inputs.fields(action))
		end)
		install(device, "SendMousePosition", function(_self: Environment.Object, at: Position)
			if touchMode() then
				touchMoved(at)
			else
				ensureOpen()
				hits(at, "movement")
				travelled = at
				awaitMouse()
			end
		end)
		install(
			device,
			"SendMouseButton",
			function(_self: Environment.Object, at: Position, kind: unknown, down: boolean, count: number?)
				local btn: Inputs.Button? = if kind == inputTypes.MouseButton1
					then "left"
					elseif middleType ~= nil and kind == middleType then "middle"
					elseif kind == inputTypes.MouseButton2 then "right"
					else nil
				reject(btn == nil, "mouse button other than left, right and middle")
				reject(
					count ~= nil and (type(count) ~= "number" or count < 0 or count % 1 ~= 0),
					"non-integer activation count"
				)
				if touchMode() then
					reject(btn ~= "left", assert(btn) .. " mouse button in touch mode")
					touchPressed(at, down)
				else
					ensureOpen()
					local cur = table.clone(buttonHeld)
					for _, sent in queued do
						cur[sent.name] = sent.down
					end
					admit(assert(btn), at, down, cur)
					queued[#queued + 1] = { name = assert(btn), at = at, down = down }
					awaitMouse()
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
			local phaseName = codeName(state)
			local moment = Parse.touch {
				id = id,
				x = at.X,
				y = at.Y,
				phase = assert(TOUCH_PHASES[phaseName], "SendTouch: invalid state " .. phaseName),
			}
			env.scheduler.arrive(function()
				if not closed then
					touchFinger(moment)
				end
			end)
		end)
		return device
	end)
	install(service, "GetMouseLocation", function(): unknown
		ensureOpen()
		return vec2(position.X, position.Y)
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
	local previousGamepad, previousPreferred = prop(service, "GamepadEnabled"), prop(service, "PreferredInput")
	local pluggedGamepad, pluggedPreferred, connectedQueries: { () -> () } = previousGamepad, previousPreferred, {}
	local function answerConnected()
		connectedQueries[#connectedQueries + 1] = env.fakeOn(service, "GetConnectedGamepads", function(): { unknown }
			ensureOpen()
			return { inputTypes.Gamepad1 }
		end)
		connectedQueries[#connectedQueries + 1] = env.fakeOn(
			service,
			"GetGamepadConnected",
			function(_self: Instance, kind: unknown): boolean
				ensureOpen()
				return EnumTypes.cast(inputTypes, kind, 1) == inputTypes.Gamepad1
			end
		)
	end
	local function forgetConnected()
		for i = #connectedQueries, 1, -1 do
			connectedQueries[i]()
		end
		table.clear(connectedQueries)
	end
	if options.virtualController then
		poke(service, "GamepadEnabled", true)
		poke(service, "PreferredInput", library.Enum.PreferredInput.Gamepad)
		answerConnected()
	end
	install(service, "GetKeysPressed", function(): { Instance }
		ensureOpen()
		local pressedKeys: { Instance } = {}
		for _, o in heldInputs do
			pressedKeys[#pressedKeys + 1] = o
		end
		table.sort(pressedKeys, function(l, r)
			return EnumTypes.itemValue(prop(l, "KeyCode")).Value < EnumTypes.itemValue(prop(r, "KeyCode")).Value
		end)
		return pressedKeys
	end)
	install(service, "GetMouseButtonsPressed", function(): { Instance }
		ensureOpen()
		local buttons: { Instance } = {}
		for _, name in BUTTON_ORDER do
			local obj = buttonInputs[name]
			buttons[#buttons + 1] = if buttonHeld[name] and obj then obj else nil
		end
		return buttons
	end)
	install(service, "IsMouseButtonPressed", function(_self: Instance, value: unknown): boolean
		ensureOpen()
		local kind = EnumTypes.cast(inputTypes, value, 1)
		return buttonHeld.left and kind == inputTypes.MouseButton1
			or buttonHeld.right and kind == inputTypes.MouseButton2
			or buttonHeld.middle and kind == middleType
	end)
	install(service, "IsGamepadButtonDown", function(_self: Instance, value: unknown, code: unknown): boolean
		ensureOpen()
		return EnumTypes.cast(inputTypes, value, 1) == inputTypes.Gamepad1
			and gamepad.isDown(EnumTypes.cast(library.Enum.KeyCode, code, 2))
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
			for _, rate in rates do
				flush(rate, seconds)
			end
		end
		if not closed and #hovered > 0 then
			layout.step()
			local inset = options.inset()
			local hitSet =
				toSet(layout.objectsAtPosition(gui, hoverPosition.X - inset.X, hoverPosition.Y - inset.Y, hovered))
			local retained: { Instance } = {}
			for _, o in hovered do
				retained[#retained + 1] = if hitSet[o] and interactable(o) then o else nil
			end
			hovered = retained
		end
	end)
	local sim: Simulated
	sim = {
		key = function(value: Key)
			sendKeyLater(Parse.key(value))
		end,
		text = sendTextLater,
		pointer = function(value: Pointer)
			local cur = Parse.pointer(value)
			local at = { X = cur.x, Y = cur.y }
			if touchMode() then
				reject(cur.button ~= "left", cur.button .. " mouse button in touch mode")
				touchMoved(at)
				touchPressed(at, cur.down)
				return
			end
			bindings.validate "movement"
			press(cur.button, at, cur.down)
			move(at, reachable(hits(at, "movement")))
		end,
		move = function(value: Inputs.Point)
			ensureOpen()
			local cur = Parse.move(value)
			reject(touchMode(), "a mouse move in touch mode")
			local at = { X = cur.x, Y = cur.y }
			move(at, reachable(hits(at, "movement")))
		end,
		wheel = function(value: Inputs.Wheel)
			ensureOpen()
			local cur = Parse.wheel(value)
			reject(touchMode(), "a mouse wheel in touch mode")
			pointerController().send({ X = cur.x, Y = cur.y }, { Wheel = cur.delta })
		end,
		touch = function(value: Touch)
			touchFinger(Parse.touch(value))
		end,
		gamepad = function(value: Inputs.Control)
			requireGamepad()
			local cur = Parse.gamepad(value)
			gamepad.change(cur.button, 0, 0, if cur.down then 1 else 0)
		end,
		stick = function(value: Inputs.Stick)
			requireGamepad()
			local cur = Parse.stick(value)
			gamepad.change(cur.stick, cur.x, cur.y, 0)
		end,
		trigger = function(value: Inputs.Trigger)
			requireGamepad()
			local cur = Parse.trigger(value)
			gamepad.change(cur.trigger, 0, 0, cur.value)
		end,
		connectGamepad = function()
			ensureOpen()
			reject(controllerActive, "a second virtual controller")
			controllerActive = true
			pluggedGamepad, pluggedPreferred = prop(service, "GamepadEnabled"), prop(service, "PreferredInput")
			answerConnected()
			poke(service, "GamepadEnabled", true)
			fire(service, "GamepadConnected", inputTypes.Gamepad1)
		end,
		disconnectGamepad = function()
			ensureOpen()
			reject(not controllerActive, "disconnecting an absent virtual controller")
			controllerActive = false
			forgetConnected()
			poke(service, "GamepadEnabled", pluggedGamepad)
			poke(service, "PreferredInput", pluggedPreferred)
			fire(service, "GamepadDisconnected", inputTypes.Gamepad1)
		end,
		secondFinger = function(value: Finger)
			secondFinger(finger(value))
		end,
		device = function(): Device
			return Inputs.device(sim)
		end,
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
			for _, c in contacts do
				c.controller.close()
			end
			table.clear(contacts)
			contactCount, primaryId = 0, nil
			if controllerActive then
				poke(service, "GamepadEnabled", previousGamepad)
				poke(service, "PreferredInput", previousPreferred)
			end
			controllerActive, closed = false, true
			forgetConnected()
			for i = #registrations, 1, -1 do
				registrations[i]()
			end
			table.clear(registrations)
			for _, name in BUTTON_ORDER do
				local obj = buttonInputs[name]
				if buttonHeld[name] and obj then
					poke(obj, "UserInputState", states.Cancel)
				end
				buttonHeld[name], buttonInputs[name], buttonPressed[name], buttonTarget[name] = false, nil, {}, nil
			end
			if second then
				poke(second.object, "UserInputState", states.Cancel)
			end
			hovered, first, firstReach, second = {}, nil, false, nil
			table.clear(activations)
			table.clear(keyActions)
			table.clear(deviceHeld)
			table.clear(reached)
			for _, rate in rates do
				rate.x, rate.y, rate.live = 0, 0, false
			end
			for _, o in owned do
				if alive(o) then
					env.releaseObject(o)
				end
			end
			table.clear(owned)
			movement, triggerClick = nil, nil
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
