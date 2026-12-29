--!strict
local Context = require "./input-context"
local Datatypes = require "./datatypes"
local Environment = require "./environment"
local Inputs = require "./input-values"
local Names = require "./datatypes/names"
local PointerInput = require "./input-pointer"
local Touch = require "./input-touch"
local Values = require "./ui-values"

type Instance = Environment.Instance
type Position = Context.Position
type Contact = { at: Position, object: Instance, reach: boolean }
type Rate = { code: string, kind: string, known: { [string]: boolean }?, x: number, y: number, live: boolean }
type Contacting = { at: Position, controller: Touch.Controller, reach: boolean }

local GESTURES = { "TouchPan", "TouchPinch", "TouchRotate", "TouchSwipe", "TouchTap" }
local TOUCH_KINDS, NO_TOUCH = { ViewportPosition = true, Bool = true }, { X = -1, Y = -1 }

local function create(context: Context.Context)
	local env, options, bindings = context.env, context.options, context.bindings
	local service, library = options.inputService, options.library
	local fireAll, recipients, scrolling = context.fireAll, context.recipients, context.scrolling
	local reject, ensureOpen, read = context.reject, context.ensureOpen, context.read
	local input, hits, touched, inputChanged = context.input, context.hits, context.touched, context.inputChanged
	local prop, poke, fire, meth = env.propertyOf, env.poke, env.fire, env.method
	local vec2, vec3, states = library.Vector2.new, library.Vector3.new, library.Enum.UserInputState
	local function touchMode(): boolean
		return prop(service, "TouchEnabled") == true and prop(service, "MouseEnabled") == false
	end
	local function touchPoint(at: Position): Position
		local gs = assert(context.guiService(), "touch input requires GuiService")
		local area = meth(gs, "GetInsetArea")(gs, library.Enum.ScreenInsets.None)
		assert(Datatypes.typeName(area) == "Rect", "GetInsetArea must return a Rect")
		local min = Values.vector(Names.fields(area).Min)
		return { X = at.X + min.X, Y = at.Y + min.Y }
	end
	local wheelRate: Rate = { code = "MouseWheel", kind = "Direction1D", x = 0, y = 0, live = false }
	local deltaRate: Rate =
		{ code = "TouchDelta", kind = "Direction2D", known = { Direction2D = true }, x = 0, y = 0, live = false }
	local pinchRate: Rate =
		{ code = "TouchPinch", kind = "Direction1D", known = { Direction1D = true }, x = 0, y = 0, live = false }
	local rates = { wheelRate, deltaRate, pinchRate }
	local function listens(rate: Rate): boolean
		return #bindings.device(rate.code, rate.kind, rate.known) > 0
	end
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
				input = context.input,
				hits = function(at)
					return context.hits(at, "movement")
				end,
				inset = options.inset,
				read = read,
				changed = function()
					context.inputChanged(library.Enum.UserInputType.MouseWheel)
				end,
				wheel = function(objects, amount)
					if #objects > 0 then
						local targets = recipients(objects)
						for _, o in targets do
							if Context.button(o) or read(o, "Active") == true then
								return
							end
						end
						if scrolling(objects) then
							return
						end
						for _, o in targets do
							reject(
								o:IsA "TextBox" and listens(wheelRate),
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
	local function touchObjects(point: Position): { Instance }
		local inset = options.inset()
		return hits({ X = point.X + inset.X, Y = point.Y + inset.Y }, "button")
	end
	local touchOptions: Touch.Options = {
		activations = {},
		service = service,
		activationWindowSeconds = options.activationWindowSeconds,
		library = library,
		createInput = input,
		targets = function(at)
			return touched(touchObjects(at))
		end,
		scroll = function(objects, x, y)
			return pointerController().drag(objects, x, y)
		end,
		focus = function(clicked, object)
			context.editor.focus(clicked, object)
		end,
		toScreen = function(at)
			local inset = options.inset()
			return { X = at.X + inset.X, Y = at.Y + inset.Y }
		end,
		detector = context.detector,
		dragOffset = context.dragOffset,
		read = read,
		changed = function()
			inputChanged(library.Enum.UserInputType.Touch)
		end,
	}
	local touch = Touch.create(env, touchOptions)
	local first: Position?, firstReach, second: Contact? = nil, false, nil
	local contacts: { [number]: Contacting }, contactCount, primaryId: number? = {}, 0, nil
	local function setTouchPos(active: boolean, at: Position)
		fireAll(bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS), vec2(at.X, at.Y))
		if active then
			context.pressDevice("TouchPosition", TOUCH_KINDS)
		else
			context.releaseDevice "TouchPosition"
		end
	end
	local function addPinch(bothReach: boolean, delta: number)
		if not bothReach then
			reject(listens(pinchRate), "TouchPinch with a finger that began on an input-consuming GuiObject")
			return
		end
		pinchRate.x += delta
	end
	local function touchActionsBound(): boolean
		return #bindings.device("TouchPosition", "ViewportPosition", TOUCH_KINDS) > 0
			or #bindings.device("TouchPosition", "Bool", TOUCH_KINDS) > 0
			or listens(pinchRate)
			or listens(deltaRate)
	end
	local function contactMoved(moving: Position, before: Position, after: Position, reach: boolean)
		if contactCount == 1 and (firstReach or reach) then
			addPinch(firstReach and reach, Context.distance(after, moving) - Context.distance(before, moving))
		end
	end
	local function touchMoved(at: Position)
		context.state.position = at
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
			addPinch(firstReach and second.reach, Context.distance(at, second.at) - Context.distance(prev, second.at))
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
		first, firstReach = at, not context.consumes((recipients(objects))) and not scrolling(objects)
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
			reject(listens(deltaRate), "TouchDelta during a two-finger touch")
			reject(not firstReach or #objects > 0, "touch InputActions when either finger begins on a GuiObject")
		end
		local controller = Touch.create(env, touchOptions)
		controller.press(point, true)
		local frameSet = Inputs.toSet(touch.scrolls())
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
	local function touchFinger(value: Inputs.Touch)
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
	local function secondFinger(value: Inputs.Finger)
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
			reject(listens(deltaRate), "TouchDelta during a two-finger touch")
			reject(
				(not firstReach or #objects > 0) and touchActionsBound(),
				"a second finger with a touch that began on a GuiObject"
			)
			local o = input(library.Enum.UserInputType.Touch)
			poke(o, "Position", vec3(point.X, point.Y, 0))
			poke(o, "UserInputState", states.Begin)
			second = { at = at, object = o, reach = #objects == 0 }
			inputChanged(library.Enum.UserInputType.Touch)
			fire(service, "InputBegan", o, gp)
			fire(service, "TouchStarted", o, gp)
			if firstReach then
				setTouchPos(false, NO_TOUCH)
			end
			return
		end
		local o = other.object
		if at.X ~= other.at.X or at.Y ~= other.at.Y then
			local before, origin = Context.distance(primary, other.at), touchPoint(other.at)
			poke(o, "Delta", vec3(point.X - origin.X, point.Y - origin.Y, 0))
			poke(o, "Position", vec3(point.X, point.Y, 0))
			poke(o, "UserInputState", states.Change)
			other.at = at
			fire(service, "InputChanged", o, gp)
			fire(service, "TouchMoved", o, gp)
			addPinch(firstReach and other.reach, Context.distance(primary, at) - before)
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
	return {
		touchMode = touchMode,
		move = touchMoved,
		press = touchPressed,
		touch = touchFinger,
		second = secondFinger,
		pointer = pointerController,
		frame = function(seconds: number)
			if pointerInput then
				pointerInput.step()
			end
			if not context.state.closed and seconds > 0 then
				for _, rate in rates do
					flush(rate, seconds)
				end
			end
		end,
		close = function()
			if pointerInput then
				pointerInput.close()
			end
			touch.close()
			for _, c in contacts do
				c.controller.close()
			end
			table.clear(contacts)
			contactCount, primaryId = 0, nil
		end,
		cancel = function()
			if second then
				poke(second.object, "UserInputState", states.Cancel)
			end
			first, firstReach, second = nil, false, nil
			for _, rate in rates do
				rate.x, rate.y, rate.live = 0, 0, false
			end
		end,
	}
end

return { create = create }
