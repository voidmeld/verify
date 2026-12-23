--!strict

local createModel = require "./environment-model"
local createMethods = require "./environment-methods"
local Names = require "./datatypes/names"
local FrameTypes = require "./datatypes/cframe"
local VectorTypes = require "./datatypes/vector"
local EnumTypes = require "./datatypes/enum"
local Classes = require "./environment-classes"
local Scheduler = require "./scheduler"
local createSignals = require "./environment-signals"
local Types = require "./environment-types"
local Vm = require "./value"
local SpatialFakes = require "./spatial-fakes"
local AttachmentFakes = require "./attachment-fakes"
local AudioFakes = require "./audio-fakes"
local MessagingFakes = require "./messaging-fakes"
local TeleportFakes = require "./teleport-fakes"
local PlayerFakes = require "./player-fakes"
local InputIndex = require "./input-index"
local InputActionFakes = require "./input-action-fakes"
local HapticFakes = require "./haptic-fakes"
local TweenFakes = require "./tween-fakes"
local SpatialQueryFakes = require "./spatial-query-fakes"
type Angles = {
	read: (FrameTypes.CFrameValue) -> (number, number, number),
	make: (number, number, number) -> FrameTypes.CFrameValue,
}
local PAINT_PROPERTIES: { [string]: boolean } = {
	BackgroundColor3 = true,
	BackgroundTransparency = true,
	BorderColor3 = true,
	TextColor3 = true,
	TextTransparency = true,
	TextStrokeColor3 = true,
	TextStrokeTransparency = true,
	ImageColor3 = true,
	ImageTransparency = true,
	GroupColor3 = true,
	GroupTransparency = true,
}

local PART_POSE = { "CFrame", "Position", "Orientation", "Rotation" }
local ATTACHMENT_POSE = { "Position", "Orientation", "Rotation", "CFrame" }
local ANGLES: { [string]: Angles } = {
	Orientation = {
		read = function(frame)
			return frame:ToOrientation()
		end,
		make = FrameTypes.CFrame.fromOrientation,
	},
	Rotation = {
		read = function(frame)
			return frame:ToEulerAnglesXYZ()
		end,
		make = FrameTypes.CFrame.fromEulerAnglesXYZ,
	},
}

export type Connection = Types.Connection
export type Signal<A... = ...unknown> = Types.Signal<A...>
export type Method<A... = ...unknown, R... = ...unknown> = Types.Method<A..., R...>
export type Instance = Types.Instance
export type Object = Types.Object
export type Snapshot = Types.Snapshot
export type ClassSpec<P = { [string]: unknown }, M = { [string]: unknown }> = Types.ClassSpec<P, M>
export type DefineOptions = Types.DefineOptions
export type Limits = Types.Limits
export type HandlerErrors = Types.HandlerErrors
export type Options<P = { [string]: unknown }, M = { [string]: unknown }, F = { [string]: unknown }> = Types.Options<
	P,
	M,
	F
>
export type Computed = Types.Computed
export type Operation = Types.Operation
export type Event = Types.Event
export type ObserveFilter = Types.ObserveFilter
export type CloneHook = Types.CloneHook
export type CreateHook = Types.CreateHook
export type Mutation = Types.Mutation
export type MutationHook = Types.MutationHook
export type Facts = Types.Facts
export type Restore = Types.Restore
export type SignalHandle = Types.SignalHandle
export type Environment = Types.Environment
type Resolved = Types.Resolved
type State = Types.State
local metatableOf: (unknown) -> unknown = getmetatable

type Storage = { [{}]: State }
local objectStates: { [unknown]: State } = {}
Names.weak(objectStates)

local function instanceOf(value: unknown): Instance?
	local state = objectStates[value]
	return if state and state.class.instance then state.object else nil
end

local function assertInstance(value: unknown): Instance
	local instance = instanceOf(value)
	assert(instance ~= nil, "expected a simulated Instance")
	return instance
end

local function assertObject(value: unknown): Object
	return assert(objectStates[value], "expected a simulated Object").object
end

local function create(options: Options?): Environment
	local settings: Options = options or {}
	local limits: Limits = settings.limits or {}
	local fakes: { [string]: unknown } = PlayerFakes.defaults(assertInstance)
	local initialFakes: { [string]: unknown } = settings.fakes or {}
	local failures: { [string]: number } = {}
	local errors: { string } = {}
	local handlerErrors: HandlerErrors = settings.handlerErrors or "collect"
	if handlerErrors ~= "collect" and handlerErrors ~= "raise" then
		error('handlerErrors must be "collect" or "raise"', 2)
	end
	if
		settings.undeclaredReads ~= nil
		and settings.undeclaredReads ~= "raise"
		and settings.undeclaredReads ~= "nil"
	then
		error('undeclaredReads must be "raise" or "nil"', 2)
	end
	local raising = handlerErrors == "raise"
	local scheduler = settings.scheduler or Scheduler.create()
	local alive = 0
	local ancestryOrder = 0

	local environment = {}
	local inputActions: InputActionFakes.Controller? = nil
	local root: Instance
	local setTag: (Instance, string, boolean) -> ()
	local stateKey = {}
	local function doubleHandler(entry: Types.Override?): Vm.Value?
		return if entry ~= nil then entry.handler else nil
	end
	local newObject: (className: string, props: { [unknown]: unknown }?, isRoot: boolean, engineOwned: boolean?) -> Instance

	local model = createModel(settings)
	local specs = model.specs
	local defineClass = model.defineClass
	local resolve = model.resolve
	local isA = model.isA
	local computedEntry = model.computedEntry
	local computedFor = model.computedFor
	local writableComputed = model.writableComputed
	local defaultOf = model.defaultOf
	local sharedDefaults = model.sharedDefaults
	local defaultValueOf = model.defaultValueOf
	local readProp = Types.readProp
	local NIL_OVERRIDE = Types.NIL_OVERRIDE
	local writeProp = Types.writeProp

	type Observer = {
		callback: (event: Event) -> (),
		connected: boolean,
		operations: { [string]: boolean }?,
		members: { [string]: boolean }?,
	}
	local observers: { Observer } = {}
	local observing: { [Operation]: number } = {}
	local OPERATIONS: { Operation } = { "create", "setProperty", "setAttribute", "setParent", "destroy" }
	local cloneHooks: { { callback: CloneHook, connected: boolean } } = {}
	local createHooks: { { callback: CreateHook, connected: boolean } } = {}
	local mutationHooks: { { callback: Types.MutationHook, connected: boolean } } = {}

	local function mutated(object: Instance, mutation: Types.Mutation, member: string)
		local current = if #mutationHooks > 1 then table.clone(mutationHooks) else mutationHooks
		for index = 1, #current do
			local entry = current[index]
			if entry.connected then
				entry.callback(object, mutation, member)
			end
		end
	end

	local function injecting(operation: Operation): boolean
		return (observing[operation] or 0) > 0 or (failures[operation] or 0) > 0
	end

	local describe: (State) -> string

	local function inject(
		operation: Operation,
		state: State?,
		subject: string?,
		object: Instance,
		member: string?,
		value: unknown
	)
		local remaining = failures[operation]
		local failing = remaining ~= nil and remaining > 0
		local current: typeof(observers) = if #observers > 1 then table.clone(observers) else observers
		local event: Event? = nil
		for _, observer in current do
			if not observer.connected then
				continue
			end
			local operations, members = observer.operations, observer.members
			if operations ~= nil and not operations[operation] then
				continue
			end
			if members ~= nil and (member == nil or not members[member]) then
				continue
			end
			if event == nil then
				event = {
					operation = operation,
					subject = subject or describe(assert(state)),
					member = member,
					injected = failing,
					object = object,
					value = value,
				}
			end
			observer.callback(assert(event))
		end
		if failing then
			failures[operation] = (remaining or 0) - 1
			error(("environment: injected failure in %s"):format(operation), 0)
		end
	end

	local errorHooks: { { callback: (string) -> (), connected: boolean } } = {}
	local signals = createSignals(scheduler, errors, raising, function(message: string)
		for _, entry in table.clone(errorHooks) do
			if entry.connected then
				entry.callback(message)
			end
		end
	end)
	local newSignal = signals.newSignal
	local operation = signals.operation
	local meters = signals.meters

	local function findState(object: unknown): State?
		local state = objectStates[object]
		return if state and state.owner == stateKey then state else nil
	end

	local function stateOf(object: unknown): State
		local state = objectStates[object]
		assert(state and state.owner == stateKey, "object must belong to this environment")
		return state
	end

	local mutations, published = 0, 0
	local publishing = false
	local layoutEpoch = 0

	local function touch()
		mutations += 1
	end

	local function stampUp(object: Instance?)
		local at = object
		while at ~= nil do
			local state = stateOf(at)
			if state.layoutStamp == mutations then
				return
			end
			state.layoutStamp = mutations
			at = state.parent
		end
	end

	local function stampDown(object: Instance)
		local state = stateOf(object)
		state.downStamp = mutations
		if state.layoutStamp ~= mutations then
			state.layoutStamp = mutations
			stampUp(state.parent)
		end
	end

	local nameEpoch = Types.epoch
	local function childNamed(state: State, name: unknown): Instance?
		local kids = state.children
		if kids == nil then
			return nil
		end
		local count = #kids
		if count >= 16 and type(name) == "string" then
			local epoch = nameEpoch.names
			if state.nameEpoch == epoch then
				local index = state.nameIndex
				if index ~= nil then
					return index[name]
				end
				local built: { [string]: Instance } = {}
				for position = count, 1, -1 do
					local child = kids[position]
					local childName = readProp(stateOf(child), "Name")
					if type(childName) == "string" then
						built[childName] = child
					end
				end
				state.nameIndex = built
				return built[name]
			end
			state.nameEpoch, state.nameIndex = epoch, nil
		end
		for position = 1, count do
			local child = kids[position]
			if readProp(stateOf(child), "Name") == name then
				return child
			end
		end
		return nil
	end

	local function valueOf(state: State, key: string): unknown
		local value = readProp(state, key)
		if value == nil and state.withheld ~= nil and state.withheld[key] ~= nil then
			error(state.withheld[key], 0)
		end
		return value
	end

	local function isObject(value: unknown): boolean
		return objectStates[value] ~= nil
	end

	local function hotShift(key: string): number?
		if key == "Changed" then
			return 0
		elseif key == "AncestryChanged" then
			return 10
		elseif key == "prop:Parent" then
			return 20
		end
		return nil
	end

	local function signalFor(state: State, key: string): Signal
		local signalsTable: { [string]: Signal } = state.signals or {}
		local existing = signalsTable[key]
		if existing == nil then
			local initial: number? = nil
			local shift = hotShift(key)
			if shift ~= nil and state.hotFires ~= nil then
				local count = bit32.extract(state.hotFires, shift, 10)
				if count > 0 then
					initial = count
					state.hotFires = bit32.replace(state.hotFires, 0, shift, 10)
				end
			end
			local fires = state.signalFires
			if fires ~= nil and fires[key] ~= nil then
				initial = (initial or 0) + fires[key]
				fires[key] = nil
			end
			local created = newSignal(initial)
			state.signals = signalsTable
			signalsTable[key] = created
			return created
		end
		return existing
	end

	local function fireSignal(state: State, key: string, ...: unknown)
		local signalsTable = state.signals
		local signal = if signalsTable ~= nil then signalsTable[key] else nil
		if signal ~= nil then
			signal:Fire(...)
		else
			local shift = hotShift(key)
			if shift ~= nil then
				local packed = state.hotFires or 0
				local count = bit32.extract(packed, shift, 10)
				if count < 1023 then
					state.hotFires = bit32.replace(packed, count + 1, shift, 10)
					return
				end
			end
			local fires: { [string]: number } = state.signalFires or {}
			state.signalFires = fires
			fires[key] = (fires[key] or 0) + 1
		end
	end

	function describe(state: State): string
		return ("%s %q"):format(state.className, tostring(readProp(state, "Name")))
	end

	local function memberError(state: State, key: string): never
		error(("%s is not a valid member of %s"):format(key, describe(state)), 3)
	end

	local memberWrites: { [string]: { { callback: (Instance, string) -> (), connected: boolean } } } = {}
	local propertyKeys: { [string]: string } = {}

	local function announce(state: State, property: string)
		local key = propertyKeys[property]
		if key == nil then
			key = "prop:" .. property
			propertyKeys[property] = key
		end
		if not isA(state.className, "ValueBase") then
			fireSignal(state, "Changed", property)
			fireSignal(state, key)
			return
		end
		fireSignal(state, key)
		if property == "Value" then
			fireSignal(state, "Changed", readProp(state, "Value"))
		end
	end

	local held: { () -> () }? = nil
	local function changed(object: Instance, state: State, property: string)
		if held and publishing then
			publishing = false
			published += 1
			table.insert(held, function()
				publishing = true
				published -= 1
				changed(object, state, property)
			end)
			return
		end
		local writes = memberWrites[property]
		if writes ~= nil then
			local current = if #writes > 1 then table.clone(writes) else writes
			for index = 1, #current do
				local entry = current[index]
				if entry.connected then
					entry.callback(object, property)
				end
			end
		end
		if
			publishing
			or property == "SelectedObject" and state.className == "GuiService"
			or property == "Offset" and state.className == "UIGradient"
			or PAINT_PROPERTIES[property] and isA(state.className, "GuiObject")
		then
			publishing = false
			published += 1
		else
			mutations += 1
			if property == "GuiState" or property == "Name" or property == "Interactable" then
				stampDown(object)
			else
				stampUp(object)
			end
		end
		if #mutationHooks > 0 and property ~= "Parent" then
			mutated(object, "property", property)
		end
		if inputActions then
			inputActions.changed(object, property, state.children ~= nil and next(state.children) ~= nil)
		end
		announce(state, property)
		local dependents = if settings.computedDependents then settings.computedDependents[property] else nil
		if dependents then
			for _, dependent in dependents do
				if computedFor(state.className, dependent) then
					announce(state, dependent)
				end
			end
		end
	end

	local function placed(state: State, key: string, value: unknown): FrameTypes.CFrameValue?
		if key == "CFrame" and Names.of(value) == "CFrame" and state.class.properties.Position ~= nil then
			return FrameTypes.expect(value, 1)
		elseif Names.of(value) ~= "Vector3" or Names.of(readProp(state, "CFrame")) ~= "CFrame" then
			return nil
		end
		local current = FrameTypes.expect(readProp(state, "CFrame"), 1)
		local given = VectorTypes.expect3(value, 1)
		if key == "Position" then
			return current.Rotation + given
		elseif ANGLES[key] ~= nil then
			return ANGLES[key].make(math.rad(given.X), math.rad(given.Y), math.rad(given.Z)) + current.Position
		end
		return nil
	end

	local function pose(state: State, key: string, value: unknown): { string }?
		local part = isA(state.className, "BasePart")
		if not part and not isA(state.className, "Attachment") then
			return nil
		end
		local frame = placed(state, key, value)
		if frame == nil then
			return nil
		end
		local class = state.class.properties
		if readProp(state, "CFrame") == frame then
			return {}
		end
		local turned: { [string]: unknown } = { CFrame = frame, Position = frame.Position }
		for name, angle in ANGLES do
			local x, y, z = angle.read(frame)
			turned[name] = VectorTypes.Vector3.new(math.deg(x) + 0, math.deg(y) + 0, math.deg(z) + 0)
		end
		local changes: { string } = {}
		for _, name in if part then PART_POSE else ATTACHMENT_POSE do
			if class[name] ~= nil and (part or name == key or readProp(state, name) ~= turned[name]) then
				writeProp(state, name, turned[name])
				table.insert(changes, name)
			end
		end
		return changes
	end

	local function assign(object: Instance, state: State, key: string, value: unknown)
		if isA(state.className, "Attachment") and (key == "WorldCFrame" or key == "WorldPosition") then
			local basis = AttachmentFakes.basis(object)
			local localFrame = if key == "WorldCFrame"
				then basis:Inverse() * FrameTypes.expect(value, 1)
				else FrameTypes.expect(readProp(state, "CFrame"), 1)
			if key == "WorldPosition" then
				localFrame = localFrame.Rotation + basis:PointToObjectSpace(VectorTypes.expect3(value, 1))
			end
			assign(object, state, "CFrame", localFrame)
			changed(object, state, key)
			return
		end
		local selecting = key == "SelectedObject" and state.className == "GuiService"
		local previous = if selecting then readProp(state, key) else nil
		local posed = pose(state, key, value)
		if posed then
			for _, name in posed do
				changed(object, state, name)
			end
			return
		end
		local coupled: string? = nil
		if key == "IgnoreGuiInset" and type(value) == "boolean" and isA(state.className, "ScreenGui") then
			local insets = EnumTypes.itemValue(readProp(state, "ScreenInsets"))
			local family = if insets then insets.EnumType else nil
			local replacement = if family
				then family:FromName(if value then "DeviceSafeInsets" else "CoreUISafeInsets")
				else nil
			if replacement and replacement ~= insets then
				writeProp(state, "ScreenInsets", replacement)
				coupled = "ScreenInsets"
			end
		end
		writeProp(state, key, value)
		if state.withheld ~= nil then
			state.withheld[key] = nil
		end
		changed(object, state, key)
		if state.class.properties.TextScaled ~= nil and state.class.properties.TextWrapped ~= nil then
			if key == "TextScaled" and value == true and readProp(state, "TextWrapped") ~= true then
				assign(object, state, "TextWrapped", true)
			elseif key == "TextWrapped" and value == false and readProp(state, "TextScaled") == true then
				assign(object, state, "TextScaled", false)
			end
		end
		if selecting then
			local old = findState(previous)
			if old ~= nil and not old.destroyed and readProp(old, "Selectable") ~= false then
				fireSignal(old, "SelectionLost")
			end
			local selected = findState(value)
			if selected ~= nil and not selected.destroyed and readProp(selected, "Selectable") ~= false then
				fireSignal(selected, "SelectionGained")
			end
		end
		if coupled then
			changed(object, state, coupled)
		end
	end

	local function subtree(object: Instance): { Instance }
		local objects: { Instance } = {}
		local function visit(current: Instance)
			table.insert(objects, current)
			local kids = stateOf(current).children
			if kids ~= nil then
				for _, child in kids do
					visit(child)
				end
			end
		end
		visit(object)
		return objects
	end

	local function upward(object: Instance): { Instance }
		local objects: { Instance } = {}
		local function visit(current: Instance)
			local kids = stateOf(current).children
			if kids ~= nil then
				for _, child in kids do
					visit(child)
				end
			end
			table.insert(objects, current)
		end
		visit(object)
		return objects
	end

	local function ancestors(parent: Instance?): { Instance }
		local objects: { Instance } = {}
		local walk = parent
		while walk ~= nil do
			table.insert(objects, walk)
			walk = stateOf(walk).parent
		end
		return objects
	end

	local function move(object: Instance, state: State, parent: Instance?)
		local previous = state.parent
		if previous == parent then
			return
		end
		nameEpoch.names += 1
		local hasKids = state.children ~= nil and #state.children > 0
		local objects: { Instance } = if hasKids then subtree(object) else { object }
		local leaving: { Instance } = if previous ~= nil then ancestors(previous) else {}
		local joining: { Instance } = if parent ~= nil then ancestors(parent) else {}
		while #leaving > 0 and #joining > 0 and leaving[#leaving] == joining[#joining] do
			table.remove(leaving)
			table.remove(joining)
		end
		if #leaving > 0 then
			for _, descendant in objects do
				stateOf(descendant).removing = true
			end
			for _, descendant in objects do
				for _, ancestor in leaving do
					fireSignal(stateOf(ancestor), "DescendantRemoving", descendant)
				end
			end
		end
		if previous ~= nil then
			local siblings = stateOf(previous).children
			if siblings ~= nil then
				local index = table.find(siblings, object)
				if index ~= nil then
					table.remove(siblings, index)
				end
			end
		end
		state.parent = parent
		if parent ~= nil then
			local parentState = stateOf(parent)
			local kids: { Instance } = parentState.children or {}
			parentState.children = kids
			table.insert(kids, object)
		end
		for _, descendant in objects do
			local descendantState = stateOf(descendant)
			descendantState.removing = false
			if previous ~= nil and descendant == object then
				local oldOrder = descendantState.parentOrder
				if oldOrder ~= nil and table.find(leaving, previous) == nil then
					local orders: { [Instance]: number } = descendantState.ancestryOrders or {}
					descendantState.ancestryOrders = orders
					orders[previous] = oldOrder
				end
				descendantState.parentOrder = nil
			end
			if descendantState.ancestryOrders ~= nil then
				for _, ancestor in leaving do
					descendantState.ancestryOrders[ancestor] = nil
				end
			end
			if #joining > 0 then
				ancestryOrder += 1
				if #joining == 1 and descendant == object and joining[1] == parent then
					descendantState.parentOrder = ancestryOrder
				else
					local orders: { [Instance]: number } = descendantState.ancestryOrders or {}
					descendantState.ancestryOrders = orders
					for _, ancestor in joining do
						orders[ancestor] = ancestryOrder
					end
				end
			end
		end
		stampUp(previous)
		stampDown(object)
		if #mutationHooks > 0 then
			mutated(object, "parent", "Parent")
		end
		if previous ~= nil then
			fireSignal(stateOf(previous), "ChildRemoved", object)
		end
		for _, descendant in objects do
			for _, ancestor in joining do
				fireSignal(stateOf(ancestor), "DescendantAdded", descendant)
			end
		end
		if parent ~= nil then
			fireSignal(stateOf(parent), "ChildAdded", object)
		end
		if hasKids then
			for _, descendant in upward(object) do
				fireSignal(stateOf(descendant), "AncestryChanged", object, parent)
			end
		else
			fireSignal(state, "AncestryChanged", object, parent)
		end
		changed(object, state, "Parent")
	end

	local function setParent(object: Instance, state: State, parent: Instance?)
		touch()
		if injecting "setParent" then
			inject("setParent", state, nil, object, nil, parent)
		end
		if state.destroyed or state.destroying or state.removing then
			error(("The Parent property of %s is locked"):format(describe(state)), 4)
		end
		if parent ~= nil and (not isObject(parent) or not stateOf(parent).class.instance) then
			error(("Parent of %s must be an Instance of this environment"):format(describe(state)), 4)
		end
		local walk = parent
		while walk ~= nil do
			if walk == object then
				error(("Attempt to set %s as its own ancestor"):format(describe(state)), 4)
			end
			walk = stateOf(walk).parent
		end
		if
			settings.validateProperty ~= nil
			and settings.validateProperty(state.className, "Parent", parent, "set") == false
		then
			return
		end
		move(object, state, parent)
	end

	local function destroy(object: Instance, state: State)
		if state.destroyed or state.destroying then
			return
		end
		touch()
		if state.removing then
			error(("The Parent property of %s is locked"):format(describe(state)), 4)
		end
		if injecting "destroy" then
			inject("destroy", state, nil, object, nil, nil)
		end
		state.destroying = true
		if inputActions then
			inputActions.destroying(object)
		end
		fireSignal(state, "Destroying")
		if #mutationHooks > 0 then
			mutated(object, "destroy", "")
		end
		move(object, state, nil)
		if state.children ~= nil then
			for _, child in table.clone(state.children) do
				destroy(child, stateOf(child))
			end
		end
		state.destroyed = true
		alive -= 1
		if inputActions then
			inputActions.released(object)
		end
		if state.signals ~= nil then
			for _, signal in state.signals do
				signal:DisconnectAll()
			end
		end
	end

	local function memberMethod(object: Instance, state: State, key: string): Types.InstanceMethod?
		local method = state.class.methods[key]
		if method == nil then
			return nil
		end
		local found: unknown = if method == true then fakes[state.className .. "." .. key] else method
		if found == nil then
			local walk: string? = specs[state.className].super
			while found == nil and walk ~= nil do
				found = fakes[walk .. "." .. key]
				local spec = specs[walk]
				walk = if spec ~= nil then spec.super else nil
			end
		end
		if found == nil then
			return function(_self: Object, ...: unknown): ...unknown
				local override = if state.doubles ~= nil then state.doubles[key] else nil
				local handler = if override then Vm.value(override.handler) else nil
				if type(handler) == "function" then
					return handler(object, ...)
				end
				local default = if state.defaults then state.defaults[key] else nil
				if default then
					return default(object, ...)
				end
				if environment.hasFake(object, key) then
					return assert(memberMethod(object, state, key))(object, ...)
				end
				error(
					("unsupported_method: %s.%s is declared but has no simulation or configured fake"):format(
						state.className,
						key
					),
					2
				)
			end
		end
		local implementation = Vm.value(found)
		assert(type(implementation) == "function", "simulated method must be a function")
		return function(_self: Object, ...: unknown): ...unknown
			return implementation(object, ...)
		end
	end

	local universal = createMethods {
		settings = settings,
		limits = limits,
		scheduler = scheduler,
		instanceOf = instanceOf,
		cloneHooks = cloneHooks,
		stateOf = stateOf,
		childNamed = childNamed,
		isObject = isObject,
		signalFor = signalFor,
		fireSignal = fireSignal,
		injecting = injecting,
		inject = inject,
		memberError = memberError,
		changed = changed,
		destroy = destroy,
		move = move,
		isA = isA,
		computedFor = computedFor,
		writableComputed = writableComputed,
		defaultOf = defaultOf,
		newObject = function(...)
			return newObject(...)
		end,
		touch = touch,
		attributeChanged = function(object: Instance, name: string)
			stampDown(object)
			if #mutationHooks > 0 then
				mutated(object, "attribute", name)
			end
		end,
		setTag = function(object: Instance, tag: string, present: boolean)
			setTag(object, tag, present)
		end,
		root = function()
			return root
		end,
	}

	local plainReads = model.plainReads
	local function readMember(object: Instance, key: string): unknown
		local found = objectStates[object]
		local state = if found ~= nil and found.owner == stateKey then found else stateOf(object)
		local plain = plainReads[state.className]
		if plain ~= nil and plain[key] and (state.doubles == nil or state.doubles[key] == nil) then
			local overrides = state.values
			local value = if overrides ~= nil then overrides[key] else nil
			if value == nil then
				value = state.classDefaults[key]
			elseif value == NIL_OVERRIDE then
				value = nil
			end
			if value == nil and state.withheld ~= nil and state.withheld[key] ~= nil then
				error(state.withheld[key], 0)
			end
			return value
		end
		if key == "ClassName" or key == "Parent" and state.class.instance then
			local access = state.class.access[key]
			if access == nil or access == "read" then
				return if key == "ClassName" then state.className else state.parent
			end
		end
		local class = state.class
		local bound = state.bound
		local cached = if bound ~= nil then bound[key] else nil
		if
			cached ~= nil
			and (state.doubles == nil or state.doubles[key] == nil)
			and (
				class.methods[key] ~= nil
				or (class.properties[key] == nil and computedFor(state.className, key) == nil)
			)
		then
			return cached
		end
		if not state.class.instance and (key == "Name" or key == "Archivable") then
			memberError(state, key)
		end
		local access = state.class.access[key]
		if access == "callback" then
			error(
				("%s is a callback member of %s; you can only set the callback value, get is not available"):format(
					key,
					state.className
				),
				2
			)
		elseif access == "write" or access == "none" then
			error(("%s cannot be read on %s"):format(key, describe(state)), 2)
		end
		if
			class.properties[key] ~= nil
			and (state.doubles == nil or state.doubles[key] == nil)
			and not class.events[key]
			and class.methods[key] == nil
			and computedFor(state.className, key) == nil
		then
			if settings.computed == nil or table.isfrozen(settings.computed) then
				local known = plainReads[state.className]
				if known == nil then
					known = {}
					plainReads[state.className] = known
				end
				known[key] = true
			end
			return valueOf(state, key)
		end
		local override = if state.doubles ~= nil then state.doubles[key] else nil
		if override and override.handler ~= nil then
			if override.bound then
				return override.bound
			end
			local double = override.handler
			assert(type(double) == "function", "method double must be a function")
			local wrapped = operation(function(_self: Object, ...: unknown): ...unknown
				return double(object, ...)
			end)
			override.bound = wrapped
			return wrapped
		end
		if state.class.events[key] then
			return signalFor(state, key)
		end
		local property = class.methods[key] == nil
			and (class.properties[key] ~= nil or computedFor(state.className, key) ~= nil)
		if not property then
			local resolved: Types.InstanceMethod? = nil
			local default = if state.defaults then state.defaults[key] else nil
			if default then
				resolved = operation(function(_self: Object, ...: unknown): ...unknown
					return default(object, ...)
				end)
			elseif type(state.class.methods[key]) == "function" then
				local method = memberMethod(object, state, key)
				assert(method ~= nil)
				resolved = operation(method)
			else
				local builtin = Vm.value(universal(object, state, key))
				if type(builtin) == "function" then
					resolved = if key == "IsA" then builtin else operation(builtin)
				else
					local method = memberMethod(object, state, key)
					if method ~= nil then
						resolved = operation(method)
					end
				end
			end
			if resolved ~= nil then
				local store = bound or {}
				state.bound = store
				store[key] = resolved
				return resolved
			end
		end
		local getter = computedFor(state.className, key)
		if getter ~= nil then
			local computed = getter(object)
			if computed ~= nil or not writableComputed(state.className, key) then
				return computed
			end
			return valueOf(state, key)
		end
		if state.class.properties[key] ~= nil or (state.extras ~= nil and state.extras[key]) then
			return valueOf(state, key)
		end
		local child = childNamed(state, key)
		if child ~= nil then
			return child
		end
		if settings.undeclaredReads == "nil" then
			return nil
		end
		memberError(state, key)
		return nil
	end

	local function callbackGone(): never
		error(Types.CALLBACK_GONE, 0)
	end

	local function writeMember(object: Instance, key: string, value: unknown)
		local state = stateOf(object)
		if not state.class.instance and (key == "Name" or key == "Archivable") then
			memberError(state, key)
		end
		local access = state.class.access[key]
		if access == "callback" then
			local doubles = state.doubles
			local former = if doubles ~= nil then doubles[key] else nil
			if former and former.release then
				former.release()
			end
			if doubles ~= nil then
				doubles[key] = nil
			end
			if value ~= nil then
				local context = scheduler.context()
				local entry: Types.Override =
					{ handler = Vm.value(value), previous = nil, active = true, context = context }
				entry.release = scheduler.own(context, function()
					entry.context = nil
					entry.handler = Vm.value(callbackGone)
				end)
				if doubles == nil then
					local created: { [string]: Types.Override } = {}
					state.doubles = created
					created[key] = entry
				else
					doubles[key] = entry
				end
			end
			return
		elseif access == "read" or access == "none" then
			error("read-only property: " .. key, 3)
		end
		if key == "Parent" then
			if not state.class.instance then
				memberError(state, key)
			end
			setParent(object, state, instanceOf(value))
			return
		end
		local getter, writable = computedEntry(state.className, key)
		if not writable and getter ~= nil then
			error(("%s is read-only on %s"):format(key, describe(state)), 3)
		end
		local declared = state.class.properties[key] ~= nil
		if not declared and not writable then
			local isEvent = state.class.events[key] == true
			if
				type(value) == "function"
				and settings.functionDoubles == true
				and not isEvent
				and key ~= "ClassName"
			then
				local doubles = state.doubles
				if doubles == nil then
					local created: { [string]: Types.Override } = {}
					state.doubles = created
					created[key] = { handler = Vm.value(value), previous = nil, active = true }
				else
					doubles[key] = { handler = Vm.value(value), previous = nil, active = true }
				end
				return
			end
			if settings.undeclaredWrites ~= true or isEvent or key == "ClassName" or type(value) == "function" then
				memberError(state, key)
			end
		end
		if injecting "setProperty" then
			inject("setProperty", state, nil, object, key, value)
		end
		if
			settings.validateProperty ~= nil
			and settings.validateProperty(state.className, key, value, "set") == false
		then
			return
		end
		if key == "WorldPivot" and isA(state.className, "Model") then
			state.worldPivotSet = true
		end
		if readProp(state, key) == value then
			return
		end
		if not declared then
			local extras = state.extras
			if extras == nil then
				local created: { [string]: boolean } = {}
				state.extras = created
				created[key] = true
			else
				extras[key] = true
			end
		end
		assign(object, state, key, value)
	end

	local objectToString = function(object: Instance): string
		local state = stateOf(object)
		local name = readProp(state, "Name")
		return if type(name) == "string" then name else state.className
	end
	local writeOp = operation(writeMember)
	local instanceMetatable = {
		__index = readMember,
		__newindex = writeOp,
		__tostring = objectToString,
	}
	local objectMetatable = {
		__index = readMember,
		__newindex = writeOp,
		__tostring = objectToString,
	}
	Names.registerMeta(instanceMetatable, "Instance")
	Names.registerMeta(objectMetatable, "Object")

	local mint = Names.lens<<Instance>>()

	function newObject(
		className: string,
		props: { [unknown]: unknown }?,
		isRoot: boolean,
		engineOwned: boolean?
	): Instance
		local class = resolve(className)
		if class == nil then
			error(("Unable to create an Instance of type %q"):format(className), 3)
		end
		if (not class.creatable or not class.instance) and not isRoot and engineOwned ~= true then
			error(("Unable to create an Instance of type %q"):format(className), 3)
		end
		local cached = sharedDefaults(className, class)
		local values: { [string]: unknown }? = nil
		if #cached.fresh > 0 then
			local freshValues: { [string]: unknown } = {}
			for _, key in cached.fresh do
				freshValues[key] = defaultOf(className, class, key)
			end
			values = freshValues
		end
		local storage: Storage = {}
		local object = mint(setmetatable(storage, if class.instance then instanceMetatable else objectMetatable))
		local state: State = {
			owner = stateKey,
			object = object,
			className = className,
			class = class,
			classDefaults = cached.values,
			values = values,
			destroyed = false,
			destroying = false,
			removing = false,
		}
		rawset(storage, stateKey, state)
		objectStates[object] = state
		if injecting "create" then
			inject("create", nil, className, object, nil, nil)
		end
		if not isRoot then
			alive += 1
		end
		if #createHooks > 0 then
			local current = if #createHooks > 1 then table.clone(createHooks) else createHooks
			for index = 1, #current do
				local entry = current[index]
				if entry.connected then
					entry.callback(object)
				end
			end
		end
		if props ~= nil then
			for key, value in props do
				if type(key) == "string" and key ~= "Parent" then
					object[key] = value
				end
			end
			for index = 1, #props do
				local child = props[index]
				if isObject(child) then
					assertInstance(child).Parent = object
				end
			end
			if props.Parent ~= nil then
				object.Parent = instanceOf(props.Parent)
			end
		end
		return object
	end

	if settings.builtins ~= false then
		local animatorMethods: { [string]: unknown } = {
			LoadAnimation = function(_self: Instance, animation: unknown): unknown
				return newObject("AnimationTrack", { Animation = animation }, false)
			end,
		}
		local animator: ClassSpec = { super = "Instance", methods = animatorMethods }
		specs.Animator = animator
		local track = table.clone(specs.AnimationTrack)
		specs.AnimationTrack = track
		local trackMethods: { [string]: unknown } = {
			Play = function(self: Instance, _fade: number?, _weight: number?, speed: number?)
				self.IsPlaying = true
				self.TimePosition = 0
				if speed ~= nil then
					self.Speed = speed
				end
			end,
			Stop = function(self: Instance)
				if not self.IsPlaying then
					return
				end
				self.IsPlaying = false
				local stopped = signalFor(stateOf(self), "Stopped")
				local ended = signalFor(stateOf(self), "Ended")
				stopped:Fire()
				ended:Fire()
			end,
			AdjustSpeed = function(self: Instance, speed: number)
				self.Speed = speed
			end,
			AdjustWeight = function(self: Instance, weight: number)
				self.Weight = weight
			end,
		}
		track.methods = trackMethods
	end

	local heartbeat: Signal<number> = newSignal()
	if specs.Folder ~= nil then
		root = newObject("Folder", nil, true)
	else
		local folder: ClassSpec = { super = if specs.Instance ~= nil then "Instance" else nil }
		defineClass("Folder", folder)
		root = newObject("Folder", nil, true)
	end

	environment.root = root
	environment.heartbeat = heartbeat
	environment.tweens = heartbeat
	environment.tagChanged = newSignal()
	environment.scheduler = scheduler
	environment.task = {
		spawn = scheduler.spawn,
		defer = scheduler.defer,
		delay = scheduler.delay,
		wait = scheduler.wait,
		cancel = scheduler.cancel,
	}
	environment.errors = errors
	environment.defineClass = defineClass
	environment.fake = function<A..., R...>(member: string, handler: (Instance, A...) -> R...)
		fakes[member] = handler
	end
	local function classFake(state: State, member: string): boolean
		if type(state.class.methods[member]) == "function" then
			return true
		end
		local name: string? = state.className
		while name do
			if fakes[name .. "." .. member] ~= nil then
				return true
			end
			name = specs[name].super
		end
		return false
	end
	environment.hasFake = function(object: Instance, member: string): boolean
		local state = stateOf(object)
		return (state.doubles ~= nil and doubleHandler(state.doubles[member]) ~= nil)
			or (state.defaults ~= nil and state.defaults[member] ~= nil)
			or classFake(state, member)
	end
	environment.scopeMethods = function(classes: { [string]: { [string]: unknown } })
		type Methods = { [string]: Types.InstanceMethod }
		local shared: { [string]: Methods } = {}
		local installed: { [State]: Methods } = setmetatable({}, { __mode = "ks" })
		local function install(object: Object)
			local name = object.ClassName
			local declared = classes[name]
			if declared == nil then
				return
			end
			local state = stateOf(object)
			local methods = shared[name]
			if methods == nil then
				methods = {}
				shared[name] = methods
				for member, method in declared do
					if not classFake(state, member) then
						assert(
							state.class.properties[member] == nil
								and not state.class.events[member]
								and member ~= "ClassName"
								and member ~= "Parent",
							"a property or event cannot be a method double"
						)
						local handler = Vm.value(method)
						assert(type(handler) == "function", "method override must be a function")
						methods[member] = handler
					end
				end
			end
			local previous = state.defaults
			local added = methods
			if
				previous
				or (state.doubles ~= nil and next(state.doubles) ~= nil)
				or (state.extras ~= nil and next(state.extras) ~= nil)
			then
				added = {}
				for member, method in methods do
					if not (previous and previous[member]) and not (state.doubles ~= nil and state.doubles[member]) then
						assert(
							not (state.extras ~= nil and state.extras[member]),
							"a property cannot be a method double"
						)
						added[member] = method
					end
				end
			end
			if next(added) == nil then
				return
			end
			if previous then
				local combined = table.clone(previous)
				for member, method in added do
					combined[member] = method
				end
				state.defaults = combined
			else
				state.defaults = added
			end
			installed[state] = added
			if state.bound then
				for member in added do
					state.bound[member] = nil
				end
			end
		end
		local function close()
			for state, added in installed do
				local current = state.defaults
				local kept = if current and current ~= added then table.clone(current) else nil
				for member in added do
					if kept then
						kept[member] = nil
					end
					if state.bound then
						state.bound[member] = nil
					end
				end
				state.defaults = kept
			end
			table.clear(installed)
		end
		return install, close
	end
	environment.createInstance = function(className: string, props: { [unknown]: unknown }?): Instance
		return newObject(className, props, false)
	end
	environment.createEngineInstance = function(className: string, props: { [unknown]: unknown }?): Instance
		local class = resolve(className)
		assert(class ~= nil and class.instance, "engine Instance creation requires an Instance class: " .. className)
		return newObject(className, props, false, true)
	end
	environment.createEngineObject = function(className: string, props: { [unknown]: unknown }?): Object
		return newObject(className, props, false, true)
	end
	environment.releaseObject = function(object: Object)
		local mt = metatableOf(object)
		assert(mt == objectMetatable or mt == instanceMetatable, "object must belong to this environment")
		local state = stateOf(object)
		if state.class.instance then
			destroy(state.object, state)
		elseif not state.destroyed then
			state.destroyed = true
			alive -= 1
			if state.signals ~= nil then
				for _, signal in state.signals do
					signal:DisconnectAll()
				end
			end
			if state.doubles ~= nil then
				table.clear(state.doubles)
			end
		end
	end
	environment.connect = signals.connect
	environment.connectFirst = signals.connectFirst
	environment.newSignal = function<A...>(): Signal<A...>
		return newSignal()
	end
	environment.step = function(seconds: number)
		scheduler.advance(seconds)
		scheduler.drain(100000)
		heartbeat:Fire(seconds)
		if environment.tweens ~= heartbeat then
			environment.tweens:Fire(seconds)
		end
	end
	environment.now = scheduler.clock
	environment.childrenOf = function(object: Instance): { Instance }
		local kids = stateOf(object).children
		return if kids ~= nil then table.clone(kids) else {}
	end
	environment.parentOf = function(object: Instance): Instance?
		return stateOf(object).parent
	end
	environment.isA = function(object: Object, className: string): boolean
		return isA(stateOf(object).className, className)
	end
	environment.nameOf = function(object: Instance): string
		local state = stateOf(object)
		local name = readProp(state, "Name")
		return if type(name) == "string" then name else state.className
	end
	environment.hasTag = function(object: Instance, tag: string): boolean
		local tags = stateOf(object).tags
		return tags ~= nil and tags[tag] == true
	end
	environment.childWhichIsA = function(object: Instance, className: string): Instance?
		local kids = stateOf(object).children
		if kids ~= nil then
			for _, child in kids do
				if isA(stateOf(child).className, className) then
					return child
				end
			end
		end
		return nil
	end
	environment.isPropertyModified = function(object: Instance, property: string): boolean
		local state = stateOf(object)
		if state.class.properties[property] == nil then
			memberError(state, property)
		end
		return readProp(state, property) ~= defaultValueOf(state.className, state.class, property)
	end
	environment.descendantOrderOf = function(ancestor: Instance, object: Instance): number?
		local state = stateOf(object)
		if state.parent == ancestor and state.parentOrder ~= nil then
			return state.parentOrder
		end
		local orders = state.ancestryOrders
		return if orders ~= nil then orders[ancestor] else nil
	end
	environment.propertyOf = function(object: Object, key: string): unknown
		local state = stateOf(object)
		return if state.class.access[key] == "callback"
			then doubleHandler(if state.doubles ~= nil then state.doubles[key] else nil)
			else valueOf(state, key)
	end
	environment.callbackContext = function(object: Object, key: string): unknown
		local doubles = stateOf(object).doubles
		local entry = if doubles ~= nil then doubles[key] else nil
		return if entry then entry.context else nil
	end
	environment.defaultPropertyOf = function(object: Instance, key: string): unknown
		local state = stateOf(object)
		if state.class.properties[key] == nil then
			memberError(state, key)
		end
		return defaultOf(state.className, state.class, key)
	end
	environment.defaultClassProperty = function(className: string, key: string): unknown
		local class = resolve(className)
		assert(class ~= nil and class.properties[key] ~= nil, "unknown class property: " .. className .. "." .. key)
		return defaultOf(className, class, key)
	end
	environment.tagsOf = function(object: Instance): { string }
		local tags: { string } = {}
		local stateTags = stateOf(object).tags
		if stateTags ~= nil then
			for tag in stateTags do
				table.insert(tags, tag)
			end
			table.sort(tags)
		end
		return tags
	end
	setTag = function(object: Instance, tag: string, present: boolean)
		local state = stateOf(object)
		assert(type(tag) == "string" and type(present) == "boolean", "invalid tag mutation")
		if (state.tags ~= nil and state.tags[tag] == true) == present then
			return
		end
		touch()
		if present then
			local stateTags = state.tags
			if stateTags == nil then
				local created: { [string]: boolean } = {}
				state.tags = created
				created[tag] = true
			else
				stateTags[tag] = true
			end
		elseif state.tags ~= nil then
			state.tags[tag] = nil
		end
		stampDown(object)
		if #mutationHooks > 0 then
			mutated(object, "tag", tag)
		end
		environment.tagChanged:Fire(object, tag, present)
	end
	environment.setTag = setTag
	environment.attributeOf = function(object: Instance, name: string): unknown
		local attrs = stateOf(object).attributes
		return if attrs ~= nil then attrs[name] else nil
	end
	environment.isAlive = function(object: Object): boolean
		return not stateOf(object).destroyed
	end
	environment.liveObjects = function(): number
		return alive
	end
	environment.liveConnections = function(): number
		return signals.liveConnections()
	end
	environment.poke = operation(function(object: Instance, key: string, value: unknown)
		local state = stateOf(object)
		local declared = state.class.properties[key] ~= nil
		local getter, writable = computedEntry(state.className, key)
		if not writable and getter ~= nil then
			error(("%s is computed on %s"):format(key, describe(state)), 3)
		end
		if not declared and not writable and settings.undeclaredWrites ~= true then
			memberError(state, key)
		end
		if
			settings.validateProperty ~= nil
			and settings.validateProperty(state.className, key, value, "poke") == false
		then
			return
		end
		if key == "WorldPivot" and isA(state.className, "Model") then
			state.worldPivotSet = true
		end
		if readProp(state, key) == value then
			return
		end
		if not declared then
			local extras = state.extras
			if extras == nil then
				local created: { [string]: boolean } = {}
				state.extras = created
				created[key] = true
			else
				extras[key] = true
			end
		end
		assign(object, state, key, value)
	end)
	environment.publish = function(object: Instance, key: string, value: unknown)
		publishing = true
		environment.poke(object, key, value)
		publishing = false
	end
	environment.publishTogether = function(publish: () -> ())
		local signals: { () -> () } = {}
		held = signals
		local ok, problem = pcall(publish)
		held = nil
		for _, signal in signals do
			signal()
		end
		if not ok then
			error(problem, 0)
		end
	end
	environment.withhold = function(object: Instance, key: string, reason: string)
		local state = stateOf(object)
		local withheld = state.withheld or {}
		if withheld[key] == reason then
			return
		end
		withheld[key] = reason
		state.withheld = withheld
		writeProp(state, key, nil)
		publishing = true
		changed(object, state, key)
	end
	environment.touch = touch
	environment.layoutStamp = function(object: Instance): number
		local state = stateOf(object)
		local best = state.layoutStamp or 0
		local down = state.downStamp
		if down ~= nil and down > best then
			best = down
		end
		local at = state.parent
		while at ~= nil do
			local parentState = stateOf(at)
			local pDown = parentState.downStamp
			if pDown ~= nil and pDown > best then
				best = pDown
			end
			at = parentState.parent
		end
		return best
	end
	environment.layoutEpoch = function(): number
		return layoutEpoch
	end
	environment.invalidateLayout = function(subtree: Instance?)
		touch()
		if subtree then
			stampDown(subtree)
		else
			layoutEpoch = mutations
		end
	end
	environment.stampLayout = function(object: Instance)
		touch()
		stampUp(object)
	end
	environment.revision = function(): (number, number)
		return mutations, published
	end
	environment.fire = operation(function(object: Instance, event: string, ...: unknown)
		local state = stateOf(object)
		if not state.class.events[event] then
			memberError(state, event)
		end
		fireSignal(state, event, ...)
	end)
	environment.fakeOn = function<O, A..., R...>(object: O, name: string, handler: (O, A...) -> R...)
		local state = stateOf(object)
		if
			state.class.properties[name] ~= nil
			or state.class.events[name] == true
			or name == "ClassName"
			or name == "Parent"
			or (state.extras ~= nil and state.extras[name])
		then
			error(("%s of %s is a property or event and cannot be a method double"):format(name, describe(state)), 2)
		end
		local doubles: { [string]: Types.Override } = state.doubles or {}
		state.doubles = doubles
		local entry: Types.Override = { handler = Vm.value(handler), previous = doubles[name], active = true }
		doubles[name] = entry
		return function()
			if not entry.active then
				return
			end
			entry.active = false
			entry.handler = nil
			entry.bound = nil
			if doubles[name] == entry then
				local previous = entry.previous
				while previous ~= nil and not previous.active do
					previous = previous.previous
				end
				if previous ~= nil then
					doubles[name] = previous
				else
					doubles[name] = nil
				end
				entry.previous = nil
			end
		end
	end
	environment.snapshot = function(object: Instance): Snapshot
		local function walk(current: Instance): Snapshot
			local state = stateOf(current)
			local properties: { [string]: unknown } = {}
			for key in state.classDefaults do
				if key ~= "Name" then
					local value = readProp(state, key)
					if value ~= nil then
						properties[key] = value
					end
				end
			end
			if state.values ~= nil then
				for key, raw in state.values do
					if key ~= "Name" and raw ~= Types.NIL_OVERRIDE then
						properties[key] = raw
					end
				end
			end
			local children: { Snapshot } = {}
			if state.children ~= nil then
				for _, child in state.children do
					table.insert(children, walk(child))
				end
			end
			return {
				className = state.className,
				name = readProp(state, "Name"),
				properties = properties,
				attributes = if state.attributes ~= nil then table.clone(state.attributes) else {},
				children = children,
			}
		end
		return walk(object)
	end
	environment.failNext = function(operation: Operation, times: number?)
		failures[operation] = (failures[operation] or 0) + (times or 1)
	end
	environment.clearFailures = function()
		table.clear(failures)
	end
	environment.pendingFailures = function(): number
		local total = 0
		for _, remaining in failures do
			total += remaining
		end
		return total
	end
	local function subscribe<T>(entries: { { callback: T, connected: boolean } }, callback: T): Connection
		local entry = { callback = callback, connected = true }
		table.insert(entries, entry)
		local connection = { Connected = true }
		function connection.Disconnect(_self: Connection)
			entry.connected = false
			connection.Connected = false
			local index = table.find(entries, entry)
			if index ~= nil then
				table.remove(entries, index)
			end
		end
		return connection
	end
	environment.observe = function(listener: (event: Event) -> (), filter: ObserveFilter?): Connection
		local operations: { [string]: boolean }? = nil
		local members: { [string]: boolean }? = nil
		if filter ~= nil and filter.operations ~= nil then
			local chosen: { [string]: boolean } = {}
			for _, operation in filter.operations do
				chosen[operation] = true
			end
			operations = chosen
		end
		if filter ~= nil and filter.members ~= nil then
			local chosen: { [string]: boolean } = {}
			for _, member in filter.members do
				chosen[member] = true
			end
			members = chosen
		end
		local entry: Observer = { callback = listener, connected = true, operations = operations, members = members }
		table.insert(observers, entry)
		for _, operation: Operation in OPERATIONS do
			if operations == nil or operations[operation] then
				observing[operation] = (observing[operation] or 0) + 1
			end
		end
		local connection = { Connected = true }
		function connection.Disconnect(_self: Connection)
			if not entry.connected then
				return
			end
			entry.connected = false
			connection.Connected = false
			local index = table.find(observers, entry)
			if index ~= nil then
				table.remove(observers, index)
			end
			local selected = operations
			for _, operation: Operation in OPERATIONS do
				if selected == nil or selected[operation] then
					observing[operation] = (observing[operation] or 0) - 1
				end
			end
		end
		return connection
	end
	environment.onClone = function(hook: CloneHook): Connection
		return subscribe(cloneHooks, hook)
	end
	environment.onCreate = function(hook: CreateHook): Connection
		return subscribe(createHooks, hook)
	end
	environment.onHandlerError = function(hook: (message: string) -> ()): Connection
		return subscribe(errorHooks, hook)
	end
	environment.onMutation = function(hook: Types.MutationHook): Connection
		return subscribe(mutationHooks, hook)
	end
	local hidden: { [string]: Types.Hidden } = {}
	environment.hide = function(name: string, entry: Types.Hidden)
		hidden[name] = entry
	end
	environment.hiddenChanged = function(object: Instance, name: string)
		if #mutationHooks > 0 then
			mutated(object, "hidden", name)
		end
	end
	environment.hiddenOf = function(object: Instance, name: string): Types.Restore?
		return assert(hidden[name], "unknown hidden state: " .. name)(object)
	end
	environment.factsOf = function(object: Instance): Types.Facts
		local state = stateOf(object)
		local properties: { [string]: unknown } = {}
		if state.values ~= nil then
			for key, raw in state.values do
				local value = if raw == Types.NIL_OVERRIDE then nil else raw
				if value ~= defaultValueOf(state.className, state.class, key) then
					properties[key] = value
				end
			end
		end
		local concealed: { [string]: Types.Restore } = {}
		for name, read in hidden do
			local restore = read(object)
			if restore then
				concealed[name] = restore
			end
		end
		return {
			className = state.className,
			properties = properties,
			attributes = if state.attributes ~= nil then table.clone(state.attributes) else {},
			tags = environment.tagsOf(object),
			hidden = concealed,
			worldPivotSet = state.worldPivotSet,
		}
	end
	environment.replaceAttributes = function(object: Instance, attributes: { [string]: unknown })
		stateOf(object).attributes = if next(attributes) ~= nil then table.clone(attributes) else nil
		stampDown(object)
	end
	environment.adopt = function(facts: Types.Facts): Instance
		local object = newObject(facts.className, nil, false, true)
		local state = stateOf(object)
		for key, value in facts.properties do
			writeProp(state, key, value)
			if state.class.properties[key] == nil then
				local extras: { [string]: boolean } = state.extras or {}
				state.extras = extras
				extras[key] = true
			end
		end
		if next(facts.attributes) ~= nil then
			state.attributes = table.clone(facts.attributes)
		end
		if #facts.tags > 0 then
			local stateTags: { [string]: boolean } = {}
			for _, tag in facts.tags do
				stateTags[tag] = true
			end
			state.tags = stateTags
		end
		state.worldPivotSet = facts.worldPivotSet
		return object
	end
	environment.onMemberWrite = function(members: { string }, callback: (Instance, string) -> ()): Connection
		local connections: { Connection } = {}
		for _, member in members do
			local entries = memberWrites[member] or {}
			memberWrites[member] = entries
			table.insert(connections, subscribe(entries, callback))
		end
		local connection = { Connected = true }
		function connection.Disconnect(_self: Connection)
			connection.Connected = false
			for _, each in connections do
				each:Disconnect()
			end
		end
		return connection
	end

	environment.signalOf = function(object: Instance, event: string): SignalHandle
		local state = stateOf(object)
		if not state.class.events[event] then
			memberError(state, event)
		end
		local signal = signalFor(state, event)
		local meter = meters[signal]
		return {
			fire = function(...: unknown)
				signal:Fire(...)
			end,
			connections = meter.connections,
			fires = meter.fires,
		}
	end
	environment.assertInstance = assertInstance
	environment.assertObject = assertObject
	environment.method = function(object: Object, name: string): Types.InstanceMethod
		local owned = assert(objectStates[object], "expected a simulated Object").object
		local method = Vm.value(readMember(owned, name))
		assert(type(method) == "function", "expected a simulated method: " .. name)
		return method
	end
	environment.event = function(object: Object, name: string): Signal
		local state = stateOf(object)
		assert(state.class.events[name], "expected a simulated event: " .. name)
		return signalFor(state, name)
	end
	environment.connectionsOf = function<A...>(signal: Signal<A...>): number
		local meter = meters[signal]
		if meter == nil then
			error("signal was not created by this environment", 2)
		end
		return meter.connections()
	end
	environment.firesOf = function<A...>(signal: Signal<A...>): number
		local meter = meters[signal]
		if meter == nil then
			error("signal was not created by this environment", 2)
		end
		return meter.fires()
	end
	environment.connectionsOfInstance = function(object: Instance): number
		local total = 0
		local signalsTable = stateOf(object).signals
		if signalsTable ~= nil then
			for _, signal in signalsTable do
				total += meters[signal].connections()
			end
		end
		return total
	end
	SpatialFakes.attach(environment, function(object: Instance): boolean
		return stateOf(object).worldPivotSet == true
	end)
	AudioFakes.attach(environment)
	MessagingFakes.attach(environment)
	TeleportFakes.attach(environment)
	InputIndex.attach(environment)
	inputActions = InputActionFakes.attach(environment)
	local modifierProvider: ((string) -> boolean)? = nil
	environment.provideModifierKeys = function(provider: (string) -> boolean): () -> ()
		modifierProvider = provider
		return function()
			if modifierProvider == provider then
				modifierProvider = nil
			end
		end
	end
	environment.fake("InputObject.IsModifierKeyDown", function(_input: Instance, modifier: unknown): boolean
		local provider = modifierProvider
		if provider == nil then
			return false
		end
		return provider(tostring(modifier):match "([^%.]+)$" or tostring(modifier))
	end)
	HapticFakes.attach(environment)
	TweenFakes.attach(environment)
	SpatialQueryFakes.attach(environment)
	for member, handler in initialFakes do
		fakes[member] = handler
	end
	return environment
end

local function isInstance(value: unknown): boolean
	return Names.registered(value) == "Instance"
end

local function read(value: unknown, key: unknown): unknown
	local state = objectStates[value]
	if state ~= nil then
		assert(type(key) == "string", "simulated Object members require a name")
		return state.object[key]
	end
	if Names.of(value) ~= nil then
		return Names.read(value, key)
	end
	assert(type(value) == "table", "expected a table or simulated datatype")
	for name, item in value do
		if name == key then
			return item
		end
	end
	return nil
end

return {
	invoke = Vm.invoke,
	read = read,
	vm = Vm,
	write = Vm.write,
	create = create,
	isInstance = isInstance,
	assertInstance = assertInstance,
	assertObject = assertObject,
	typeName = Names.kind,
	BASIC_CLASSES = Classes,
}
