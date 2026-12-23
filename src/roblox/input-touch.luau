--!strict
local Environment = require "./environment"
local Datatypes = require "./datatypes"

type Instance = Environment.Instance
type Point = { X: number, Y: number }
export type Targets = {
	objects: { Instance },
	hovered: { Instance },
	received: { Instance },
	button: Instance?,
	sunk: boolean,
}
export type Options = {
	service: Instance,
	library: Datatypes.Library,
	createInput: (unknown) -> Instance,
	targets: (Point) -> Targets,
	scroll: ({ Instance }, number, number) -> boolean,
	detector: ({ Instance }) -> Instance?,
	dragOffset: (Instance, number, number) -> unknown,
	read: (Instance, string) -> unknown,
	changed: () -> (),
	focus: (Instance?, Instance) -> (),
	toScreen: (Point) -> Point,
	activationWindowSeconds: number,
	activations: Activations?,
}
export type Activations = { [Instance]: { released: number, count: number } }
export type Controller = {
	move: (Point) -> (),
	press: (Point, boolean) -> (),
	scrolls: () -> { Instance },
	close: () -> (),
}

local WEAK_K = { __mode = "ks" }

local function toSet(list: { Instance }): { [Instance]: boolean }
	local set: { [Instance]: boolean } = {}
	for _, item in list do
		set[item] = true
	end
	return set
end

local function create(env: Environment.Environment, options: Options): Controller
	local library, service, states = options.library, options.service, options.library.Enum.UserInputState
	local contact: Instance?, detector: Instance? = nil, nil
	local previous: Point = { X = 0, Y = 0 }
	local origin: Point = previous
	local hovered: { Instance }, reached: { Instance }, pressed: { Instance }, scrollHits: { Instance }, longTargets: { Instance } =
		{}, {}, {}, {}, {}
	local cancelled, longPending, longActive, longSunk = false, false, false, false
	local activations: Activations = options.activations or {}
	do
		local weak = activations
		setmetatable(weak, WEAK_K)
	end
	local function firePair(a: string, b: string, object: Instance, consumed: boolean)
		env.fire(service, a, object, consumed)
		env.fire(service, b, object, consumed)
	end
	local function update(object: Instance, at: Point, state: unknown, moving: boolean)
		env.poke(object, "UserInputState", state)
		env.poke(object, "Position", library.Vector3.new(at.X, at.Y, 0))
		env.poke(
			object,
			"Delta",
			if moving then library.Vector3.new(at.X - previous.X, at.Y - previous.Y, 0) else library.Vector3.zero
		)
		previous = at
	end
	local function drag(at: Point, event: string)
		local active = detector
		if active and env.isAlive(active) then
			env.poke(active, "DragUDim2", options.dragOffset(active, at.X - origin.X, at.Y - origin.Y))
			env.fire(active, event, library.Vector2.new(at.X, at.Y))
		end
	end
	local function transition(
		at: Point,
		targets: { Instance },
		received: { Instance },
		object: Instance,
		ending: boolean
	)
		local hoveredSet, targetSet, reachedSet, receivedSet =
			toSet(hovered), toSet(targets), toSet(reached), toSet(received)
		if not detector then
			for _, target in received do
				if hoveredSet[target] then
					env.fire(target, "InputChanged", object)
				end
			end
		end
		for _, old in hovered do
			if env.isAlive(old) and not targetSet[old] then
				env.fire(old, "MouseLeave", at.X, at.Y)
				if reachedSet[old] and (not detector or ending) then
					env.fire(old, "InputEnded", object)
				end
			end
		end
		for _, target in targets do
			if not hoveredSet[target] then
				env.fire(target, "MouseEnter", at.X, at.Y)
				if receivedSet[target] then
					env.fire(target, "InputBegan", object)
				end
			end
		end
		hovered, reached = targets, received
	end
	local function signalButton(target: Instance?, event: string, at: Point)
		if target and env.isAlive(target) and not options.detector { target } then
			env.fire(target, event, at.X, at.Y)
		end
	end
	local function longPress(at: Point, state: unknown)
		local s = options.toScreen(at)
		local points = { library.Vector2.new(s.X, s.Y) }
		for _, target in longTargets do
			if env.isAlive(target) then
				env.fire(target, "TouchLongPress", points, state)
			end
		end
		env.fire(service, "TouchLongPress", { library.Vector2.new(at.X, at.Y) }, state, longSunk)
	end
	return {
		move = function(at)
			local object = contact
			if not object or at.X == previous.X and at.Y == previous.Y then
				return
			end
			local reach, dx, dy = options.targets(at), at.X - origin.X, at.Y - origin.Y
			longPending = if dx * dx + dy * dy >= 25 then false else longPending
			cancelled = if not detector and options.scroll(scrollHits, previous.X - at.X, previous.Y - at.Y)
				then true
				else cancelled
			update(object, at, states.Change, true)
			drag(at, "DragContinue")
			for _, target in reach.hovered do
				env.fire(target, "MouseMoved", at.X, at.Y)
			end
			transition(at, reach.hovered, reach.received, object, false)
			if longActive then
				longPress(at, states.Change)
			end
			firePair("InputChanged", "TouchMoved", object, detector ~= nil or reach.sunk)
		end,
		press = function(at, down)
			assert(down == (contact == nil), "VirtualInput::SendMouseButton: duplicate button state.")
			local reach = options.targets(at)
			local received = reach.received
			local object = contact or options.createInput(library.Enum.UserInputType.Touch)
			update(object, at, if down then states.Begin else states.End, false)
			options.changed()
			if down then
				contact, origin, pressed, cancelled, scrollHits = object, at, received, false, reach.objects
				longTargets = if reach.sunk then { received[#received] } else received
				longPending, longActive, longSunk = true, false, reach.sunk
				env.scheduler.delay(0.5, function()
					if contact == object and longPending then
						longPending, longActive = false, true
						longPress(previous, states.Begin)
					end
				end)
				detector = options.detector(received)
				if detector then
					drag(at, "DragStart")
				else
					signalButton(reach.button, "MouseButton1Down", at)
				end
				transition(at, reach.hovered, received, object, false)
				options.focus(received[1], object)
				firePair("InputBegan", "TouchStarted", object, detector ~= nil or reach.sunk)
			else
				local consumed = detector ~= nil or reach.sunk
				longPending = false
				drag(at, "DragEnd")
				if not detector and not cancelled then
					signalButton(reach.button, "MouseButton1Up", at)
					local receivedSet = toSet(received)
					for _, target in pressed do
						if target:IsA "GuiButton" and receivedSet[target] and env.isAlive(target) then
							if options.read(target, "Active") == true then
								local prior, released = activations[target], env.now()
								local count = if prior
										and released - prior.released < options.activationWindowSeconds
									then prior.count + 1
									else 0
								activations[target] = { released = released, count = count }
								env.fire(target, "Activated", object, count)
							end
							env.fire(target, "MouseButton1Click")
						end
					end
				end
				transition(at, {}, {}, object, true)
				firePair("InputEnded", "TouchEnded", object, consumed)
				if longActive then
					longActive = false
					longPress(at, states.End)
				end
				contact, detector, pressed, longTargets, scrollHits = nil, nil, {}, {}, {}
			end
		end,
		scrolls = function(): { Instance }
			local found: { Instance }, seen: { [Instance]: boolean } = {}, {}
			for _, object in scrollHits do
				local frame = if object:IsA "ScrollingFrame"
					then object
					else object:FindFirstAncestorWhichIsA "ScrollingFrame"
				if frame and not seen[frame] then
					seen[frame], found[#found + 1] = true, frame
				end
			end
			return found
		end,
		close = function()
			longPending, longActive = false, false
			if contact then
				env.poke(contact, "UserInputState", states.Cancel)
			end
			contact, detector, hovered, reached, pressed, longTargets, scrollHits = nil, nil, {}, {}, {}, {}, {}
			table.clear(activations)
		end,
	}
end

return { create = create }
