--!strict
local Actions = require "./input-actions"
local Controls = require "./input-controls"
local Datatypes = require "./datatypes"
local Environment = require "./environment"
local Layout = require "./ui-layout"
local Text = require "./input-text"
local Touch = require "./input-touch"
local Values = require "./ui-values"
local VectorTypes = require "./datatypes/vector"

type Instance = Environment.Instance
type BoundAction = Actions.BoundAction
export type Position = { X: number, Y: number }
export type Options = {
	playerGui: Environment.Instance,
	inputService: Environment.Instance,
	layout: Layout.Controller,
	inset: () -> { X: number, Y: number },
	library: Datatypes.Library,
	activationWindowSeconds: number,
	read: ((Environment.Instance, string) -> unknown)?,
	virtualController: boolean?,
}

export type State = {
	closed: boolean,
	position: Position,
	lastInput: unknown,
	owned: { Environment.Object },
	registrations: { () -> () },
}

local codeName = Actions.codeName
local FULL_DEFLECTION, PRESSED_THRESHOLD, RELEASED_THRESHOLD = 0.999, 0.5, 0.2
local COMPOSITE_DIRS = { "Up", "Down", "Left", "Right" }
local ANALOG: { [string]: boolean } = { Direction1D = true }
local MODIFIER_KEYS: { [string]: { string } } = {
	Shift = { "LeftShift", "RightShift" },
	Ctrl = { "LeftControl", "RightControl" },
	Alt = { "LeftAlt", "RightAlt" },
	Meta = { "LeftMeta", "RightMeta", "LeftSuper", "RightSuper" },
}
local DRAG_LIMITS = { "MinDragTranslation", "MaxDragTranslation" }

local function button(o: Instance): boolean
	return o:IsA "GuiButton" or o:IsA "TextButton" or o:IsA "ImageButton"
end
local function distance(a: Position, b: Position): number
	return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2)
end

local function create(env: Environment.Environment, options: Options)
	local gui, service, layout, library = options.playerGui, options.inputService, options.layout, options.library
	local prop, poke, fire = env.propertyOf, env.poke, env.fire
	local vec3, states, none = library.Vector3.new, library.Enum.UserInputState, library.Enum.KeyCode.None
	local heldKeys: { [string]: true }, triggerConsumed: { [string]: boolean } = {}, {}
	local state: State = {
		closed = false,
		position = { X = 0, Y = 0 },
		lastInput = library.Enum.UserInputType.MouseMovement,
		owned = {},
		registrations = {},
	}
	local context =
		{ env = env, options = options, state = state, heldKeys = heldKeys, triggerConsumed = triggerConsumed }
	function context.install<O, A..., R...>(object: O, name: string, handler: (O, A...) -> R...)
		state.registrations[#state.registrations + 1] = env.fakeOn(object, name, handler)
	end
	local function unsupported(reason: string): never
		error("unsupported_simulated_input: " .. reason, 0)
	end
	function context.reject(bad: boolean, reason: string)
		if bad then
			unsupported(reason)
		end
	end
	function context.ensureOpen()
		assert(not state.closed, "input is closed")
	end
	function context.inputChanged(kind: unknown)
		if state.lastInput ~= kind then
			state.lastInput = kind
			if service.LastInputTypeChanged ~= nil then
				fire(service, "LastInputTypeChanged", kind)
			end
		end
	end
	function context.read(object: Instance, property: string): unknown
		return if options.read then options.read(object, property) else object[property]
	end
	function context.guiService(): Instance?
		return (gui:FindFirstAncestorWhichIsA "DataModel" or gui):FindFirstChildOfClass "GuiService"
	end
	function context.selected(): (Instance?, Instance?)
		local gs = context.guiService()
		local sel = if gs then prop(gs, "SelectedObject") else nil
		return gs, if gs and Environment.isInstance(sel) then Environment.assertInstance(sel) else nil
	end
	function context.interactable(object: Instance): boolean
		local cur: Instance? = object
		while cur and cur ~= gui do
			if cur:IsA "GuiObject" and context.read(cur, "Interactable") == false then
				return false
			end
			cur = cur.Parent
		end
		return true
	end
	local reached: { [string]: true } = {}
	local bindings = Actions.attach(env, gui, reached, none, library.Enum.KeyCode:FromName "Unknown", unsupported)
	context.bindings = bindings
	function context.hits(at: Position, source: "movement" | "button"): { Instance }
		context.ensureOpen()
		if options.read == nil then
			local function validate(o: Instance)
				context.reject(o:IsA "StyleLink", "StyleLink without effective input properties")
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
			result[#result + 1] = if context.interactable(o) then o else nil
		end
		return result
	end
	function context.reachable(objects: { Instance }): { Instance }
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
			sunk = sunk or context.read(o, "Active") == true
		end
		return result
	end
	function context.recipients(objects: { Instance }): ({ Instance }, Instance?)
		local result: { Instance } = {}
		for _, o in context.reachable(objects) do
			result[#result + 1] = o
			if button(o) then
				return result, o
			end
		end
		return result, nil
	end
	function context.touched(objects: { Instance }): Touch.Targets
		local hov, received: { Instance }, firstBtn: Instance?, sunk = context.reachable(objects), {}, nil, false
		for _, o in hov do
			if not sunk then
				received[#received + 1] = o
				sunk = context.read(o, "Active") == true
			end
			firstBtn = if firstBtn == nil and button(o) then o else firstBtn
		end
		return { objects = objects, hovered = hov, received = received, button = firstBtn, sunk = sunk }
	end
	function context.processed(objects: { Instance }, isButton: boolean): boolean
		for _, o in objects do
			if context.read(o, "Active") == true or isButton and button(o) then
				return true
			end
		end
		return false
	end
	function context.consumes(targets: { Instance }): boolean
		for _, o in targets do
			if button(o) or o:IsA "TextBox" or context.read(o, "Active") == true then
				return true
			end
		end
		return false
	end
	function context.scrolling(objects: { Instance }): boolean
		for _, o in objects do
			if o:IsA "ScrollingFrame" or o:FindFirstAncestorWhichIsA "ScrollingFrame" ~= nil then
				return true
			end
		end
		return false
	end
	function context.input(kind: unknown): Instance
		local o = env.createEngineInstance "InputObject"
		state.owned[#state.owned + 1] = o
		poke(o, "UserInputType", kind)
		poke(o, "UserInputState", states.Change)
		poke(o, "KeyCode", none)
		poke(o, "Position", library.Vector3.zero)
		poke(o, "Delta", library.Vector3.zero)
		return o
	end
	function context.update(o: Instance, at: Position, state: unknown)
		local inset = options.inset()
		poke(o, "Position", vec3(at.X - inset.X, at.Y - inset.Y, 0))
		poke(o, "UserInputState", state)
	end
	function context.detector(targets: { Instance }): Instance?
		for _, target in targets do
			for _, child in target:GetChildren() do
				if child:IsA "UIDragDetector" and context.read(child, "Enabled") ~= false then
					local rs = tostring(context.read(child, "ResponseStyle"))
					context.reject(
						rs ~= "Enum.UIDragDetectorResponseStyle.CustomOffset",
						"UIDragDetector response other than CustomOffset"
					)
					local style = tostring(context.read(child, "DragStyle"))
					if style == "Enum.UIDragDetectorDragStyle.TranslateLine" then
						local axis = Values.vector(context.read(child, "DragAxis"))
						context.reject(
							axis.X == 0 and axis.Y == 0 or context.read(child, "ReferenceUIInstance") ~= nil,
							"UIDragDetector line axis or reference"
						)
						local anc: Instance? = target
						while anc and anc ~= gui do
							local scale = anc:FindFirstChildWhichIsA "UIScale"
							local bad = anc:IsA "GuiObject" and context.read(anc, "Rotation") ~= 0
								or scale ~= nil and context.read(scale, "Scale") ~= 1
							context.reject(bad, "UIDragDetector transformed line axis")
							anc = anc.Parent
						end
					else
						context.reject(
							style ~= "Enum.UIDragDetectorDragStyle.TranslatePlane",
							"UIDragDetector drag style other than translation"
						)
					end
					for _, limit in DRAG_LIMITS do
						local v = Values.dimensions(context.read(child, limit))
						context.reject(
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
	function context.dragOffset(detector: Instance, x: number, y: number): unknown
		if tostring(context.read(detector, "DragStyle")) == "Enum.UIDragDetectorDragStyle.TranslateLine" then
			local axis = Values.vector(context.read(detector, "DragAxis"))
			local d = (x * axis.X + y * axis.Y) / (axis.X * axis.X + axis.Y * axis.Y)
			x, y = axis.X * d, axis.Y * d
		end
		return library.UDim2.fromOffset(x, y)
	end
	local deviceHeld: { [string]: { BoundAction } } = {}
	function context.fireAll(entries: { BoundAction }, value: unknown)
		for _, e in entries do
			if env.isAlive(e.action) then
				env.method(e.action, "Fire")(e.action, value)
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
	function context.pressDevice(code: string, known: { [string]: boolean })
		local entries = bindings.device(code, "Bool", known)
		deviceHeld[code] = entries
		context.fireAll(entries, true)
	end
	function context.releaseDevice(code: string)
		local entries = deviceHeld[code]
		deviceHeld[code] = nil
		if entries then
			context.fireAll(entries, false)
		end
	end
	context.withdrawModifiers = env.provideModifierKeys(function(name: string): boolean
		local keys = MODIFIER_KEYS[name]
		context.reject(keys == nil, "ModifierKey " .. name)
		for _, k in assert(keys) do
			if heldKeys[k] then
				return true
			end
		end
		return false
	end)
	local keyActions: { [string]: { BoundAction } } = {}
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
				if bindings.modifiersHeld(b) then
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
			env.method(e.action, "Fire")(e.action, library.Vector2.new(x, y))
		end)
	end
	function context.deliverActions(code: string, down: boolean)
		reached[code] = if down then true else nil
		deliverComposite(code)
		if not down then
			for key, actions in keyActions do
				for _, e in actions do
					if
						key ~= code
						and env.isAlive(e.binding)
						and codeName(prop(e.binding, "PrimaryModifier")) ~= code
						and codeName(prop(e.binding, "SecondaryModifier")) ~= code
					then
						continue
					end
					if env.isAlive(e.action) then
						env.method(e.action, "Fire")(e.action, false)
					end
				end
			end
			keyActions[code] = nil
			return
		end
		local actions: { BoundAction } = {}
		keyActions[code] = actions
		forEachSink(bindings.bound(code, nil, nil, if Controls.TRIGGERS[code] then ANALOG else nil), function(e)
			env.method(e.action, "Fire")(e.action, down)
			actions[#actions + 1] = e
		end)
	end
	function context.releaseReached(code: string)
		if reached[code] then
			context.deliverActions(code, false)
		end
	end
	function context.deliverAxis(code: string, object: Instance)
		local pos = VectorTypes.expect3(prop(object, "Position"), 1)
		forEachSink(bindings.bound(code, "Direction2D"), function(e)
			local mag = math.sqrt(pos.X * pos.X + pos.Y * pos.Y)
			context.reject(
				mag > 0 and mag < FULL_DEFLECTION,
				code
					.. " held part way on a bound InputAction; how InputBinding.Deadzone shapes the value is not measured"
			)
			local vs, uniform = prop(e.binding, "Vector2Scale"), prop(e.binding, "Scale")
			local v, s =
				if vs == nil then { X = 1, Y = 1 } else Values.vector(vs),
				if type(uniform) == "number" then uniform else 1
			env.method(e.action, "Fire")(e.action, library.Vector2.new(pos.X * v.X * s, pos.Y * v.Y * s))
		end)
	end
	function context.settleTrigger(code: string, value: number)
		if value == 0 then
			triggerConsumed[code] = nil
			context.releaseReached(code)
		elseif not triggerConsumed[code] then
			local down: boolean? = nil
			for _, e in bindings.bound(code, nil, nil, ANALOG) do
				local pressAt = Values.number(prop(e.binding, "PressedThreshold"))
				local releaseAt = math.min(Values.number(prop(e.binding, "ReleasedThreshold")), pressAt)
				local wanted = if reached[code] then value >= releaseAt else value > pressAt
				context.reject(down ~= nil and down ~= wanted, code .. " value between the thresholds of two bindings")
				down = wanted
			end
			down = if down ~= nil
				then down
				elseif reached[code] then value >= RELEASED_THRESHOLD
				else value > PRESSED_THRESHOLD
			if down and not reached[code] then
				context.deliverActions(code, true)
			elseif not down then
				context.releaseReached(code)
			end
		end
		local analog = bindings.device(code, "Direction1D")
		if #analog > 0 and (value == 0 or not triggerConsumed[code]) then
			context.reject(
				value > 0 and value < 1,
				code
					.. " held part way on a Direction1D InputAction; how InputBinding.Deadzone shapes the value is not measured"
			)
			for _, e in analog do
				env.method(e.action, "Fire")(e.action, value * Values.number(prop(e.binding, "Scale")))
			end
		end
	end
	context.editor = Text.attach(env, gui, service, context.read, button, options.inset, unsupported)
	function context.later<T>(run: (T) -> (), value: T)
		context.ensureOpen()
		env.scheduler.arrive(function()
			if not state.closed then
				run(value)
			end
		end)
	end
	function context.reset()
		table.clear(keyActions)
		table.clear(deviceHeld)
		table.clear(reached)
	end
	function context.release()
		for _, o in state.owned do
			if env.isAlive(o) then
				env.releaseObject(o)
			end
		end
		table.clear(state.owned)
	end
	return context
end

export type Context = typeof(create(...))

return { create = create, button = button, distance = distance }
