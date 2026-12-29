--!strict
local Context = require "./input-context"
local Environment = require "./environment"
local Inputs = require "./input-values"

type Instance = Environment.Instance
type Position = Context.Position
type Drag = { detector: Instance, origin: Position }

local toSet = Inputs.toSet
local WEAK_K = { __mode = "ks" }
local BUTTON_ORDER: { Inputs.Button } = { "left", "right", "middle" }
local BOOL_ONLY, POSITION_ONLY = { Bool = true }, { ViewportPosition = true }

local function create(context: Context.Context)
	local env, options, state, bindings = context.env, context.options, context.state, context.bindings
	local service, layout, library = options.inputService, options.layout, options.library
	local editor, read, reject, hits = context.editor, context.read, context.reject, context.hits
	local reachable, recipients, processed = context.reachable, context.recipients, context.processed
	local input, update, inputChanged = context.input, context.update, context.inputChanged
	local prop, poke, fire, alive = env.propertyOf, env.poke, env.fire, env.isAlive
	local vec2, vec3 = library.Vector2.new, library.Vector3.new
	local inputTypes, states = library.Enum.UserInputType, library.Enum.UserInputState
	local middleType = inputTypes:FromName "MouseButton3"
	local hoverPosition: Position, buttonPosition: Position = { X = 0, Y = 0 }, { X = 0, Y = 0 }
	local hovered: { Instance } = {}
	local buttonHeld: { [Inputs.Button]: boolean } = { left = false, right = false, middle = false }
	local buttonInputs: { [Inputs.Button]: Instance? } = {}
	local buttonPressed: { [Inputs.Button]: { Instance } } = { left = {}, right = {}, middle = {} }
	local buttonTarget: { [Inputs.Button]: Instance? } = {}
	local pressedText: Instance?, textAnchor: number?, dragging: Drag? = nil, nil, nil
	local activations: Inputs.Activations<Instance> = setmetatable({}, WEAK_K)
	local movement: Instance? = nil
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
				setState(o, if context.interactable(o) then "Idle" else "NonInteractable")
			end
		end
		table.clear(stated)
		for o, name in wanted do
			setState(o, name)
			stated[o] = true
		end
	end
	local function gui2d(at: Position): unknown
		local inset = options.inset()
		return vec2(at.X - inset.X, at.Y - inset.Y)
	end
	local function dragTo(at: Position, signal: string)
		local active = dragging
		if active and alive(active.detector) then
			poke(
				active.detector,
				"DragUDim2",
				context.dragOffset(active.detector, at.X - active.origin.X, at.Y - active.origin.Y)
			)
			fire(active.detector, signal, gui2d(at))
		end
	end
	local function move(at: Position, objects: { Instance })
		local object = movement or input(inputTypes.MouseMovement)
		movement = object
		update(object, at, states.Change)
		state.position, hoverPosition = at, at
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
		context.fireAll(bindings.device("MousePosition", "ViewportPosition", POSITION_ONLY), vec2(at.X, at.Y))
		if buttonHeld.left and dragging then
			dragTo(at, "DragContinue")
		end
		refreshStates()
	end
	local function admit(name: Inputs.Button, at: Position, down: boolean, held: { [Inputs.Button]: boolean })
		local objects = hits(at, "button")
		local targets, targetButton = recipients(objects)
		assert(down ~= held[name], "VirtualInput::SendMouseButton: duplicate button state.")
		reject(name == "middle" and down and #objects > 0, "middle mouse button pressed on a GuiObject")
		reject(
			name == "right" and down and targetButton == nil and #targets > 0,
			"right mouse button pressed on a GuiObject other than a button"
		)
		if name == "left" and down then
			context.detector(targets)
		end
		reject(
			name ~= "middle" and (name == "left" and held.right or name == "right" and held.left),
			"simultaneous left and right mouse buttons"
		)
		reject(
			name ~= "middle" and held.middle or name == "middle" and (held.left or held.right),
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
				context.pressDevice("MouseMiddleButton", BOOL_ONLY)
			else
				context.releaseDevice "MouseMiddleButton"
			end
			return
		end
		local targets, targetButton = recipients(objects)
		local isLeft = name == "left"
		local devName = if isLeft then "MouseLeftButton" else "MouseRightButton"
		if down then
			buttonPressed[name], buttonTarget[name] = targets, targetButton
			if isLeft then
				local det = context.detector(targets)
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
			if not context.consumes(targets) then
				context.pressDevice(devName, BOOL_ONLY)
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
					local count = Inputs.countActivation(activations, orig, env.now(), options.activationWindowSeconds)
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
			context.releaseDevice(devName)
		end
		if isLeft then
			refreshStates()
		end
	end
	local function press(name: Inputs.Button, at: Position, down: boolean)
		admit(name, at, down, buttonHeld)
		state.position = at
		sendButton(name, at, down)
	end
	local queued: { { name: Inputs.Button, at: Position, down: boolean } }, travelled: Position?, waiting =
		{}, nil, false
	local function deliverMouse()
		local presses, at = queued, travelled
		queued, travelled, waiting = {}, nil, false
		if state.closed then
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
		context.release()
		error(problem, 0)
	end
	return {
		move = function(at: Position)
			move(at, reachable(hits(at, "movement")))
		end,
		press = press,
		sendMove = function(at: Position)
			hits(at, "movement")
			travelled = at
			awaitMouse()
		end,
		sendButton = function(name: Inputs.Button, at: Position, down: boolean)
			local cur = table.clone(buttonHeld)
			for _, sent in queued do
				cur[sent.name] = sent.down
			end
			admit(name, at, down, cur)
			queued[#queued + 1] = { name = name, at = at, down = down }
			awaitMouse()
		end,
		nameOf = function(kind: unknown): Inputs.Button?
			return if kind == inputTypes.MouseButton1
				then "left"
				elseif middleType ~= nil and kind == middleType then "middle"
				elseif kind == inputTypes.MouseButton2 then "right"
				else nil
		end,
		held = buttonHeld,
		pressed = function(): { Instance }
			local buttons: { Instance } = {}
			for _, name in BUTTON_ORDER do
				local obj = buttonInputs[name]
				buttons[#buttons + 1] = if buttonHeld[name] and obj then obj else nil
			end
			return buttons
		end,
		retain = function()
			if #hovered == 0 then
				return
			end
			layout.step()
			local inset = options.inset()
			local hitSet = toSet(
				layout.objectsAtPosition(
					options.playerGui,
					hoverPosition.X - inset.X,
					hoverPosition.Y - inset.Y,
					hovered
				)
			)
			local retained: { Instance } = {}
			for _, o in hovered do
				retained[#retained + 1] = if hitSet[o] and context.interactable(o) then o else nil
			end
			hovered = retained
		end,
		cancel = function()
			for _, name in BUTTON_ORDER do
				local obj = buttonInputs[name]
				if buttonHeld[name] and obj then
					poke(obj, "UserInputState", states.Cancel)
				end
				buttonHeld[name], buttonInputs[name], buttonPressed[name], buttonTarget[name] = false, nil, {}, nil
			end
		end,
		reset = function()
			hovered, movement = {}, nil
			table.clear(activations)
		end,
	}
end

return { create = create }
