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
	local defaultsOf = model.defaultsOf
	local defaultValueOf = model.defaultValueOf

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
	local layoutStamps: { [Instance]: number } = {}
	setmetatable(layoutStamps, { __mode = "ks" })
	local layoutEpoch = 0

	local function touch()
		mutations += 1
	end

	local function stampUp(object: Instance?)
		local at = object
		while at ~= nil do
			if layoutStamps[at] == mutations then
				return
			end
			layoutStamps[at] = mutations
			local state = stateOf(at)
			at = if state then state.parent else nil
		end
	end

	local function stampDown(object: Instance)
		local pending: { Instance } = { object }
		while #pending > 0 do
			local at = pending[#pending]
			pending[#pending] = nil
			layoutStamps[at] = mutations
			local state = stateOf(at)
			if state then
				for _, child in state.children do
					table.insert(pending, child)
				end
			end
		end
		local state = stateOf(object)
		stampUp(if state then state.parent else nil)
	end

	local function valueOf(state: State, key: string): unknown
		local value = state.values[key]
		if value == nil and state.withheld ~= nil and state.withheld[key] ~= nil then
			error(state.withheld[key], 0)
		end
		return value
	end

	local function isObject(value: unknown): boolean
		return objectStates[value] ~= nil
	end

	local function signalFor(state: State, key: string): Signal
		local existing = state.signals[key]
		if existing == nil then
			existing = newSignal(state.signalFires[key])
			state.signals[key] = existing
			state.signalFires[key] = nil
		end
		return existing
	end

	local function fireSignal(state: State, key: string, ...: unknown)
		local signal = state.signals[key]
		if signal ~= nil then
			signal:Fire(...)
		else
			state.signalFires[key] = (state.signalFires[key] or 0) + 1
		end
	end

	function describe(state: State): string
		return ("%s %q"):format(state.className, tostring(state.values.Name))
	end

	local function memberError(state: State, key: string): never
		error(("%s is not a valid member of %s"):format(key, describe(state)), 3)
	end

	local memberWrites: { [string]: { { callback: (Instance, string) -> (), connected: boolean } } } = {}

	local function announce(state: State, property: string)
		if not isA(state.className, "ValueBase") then
			fireSignal(state, "Changed", property)
			fireSignal(state, "prop:" .. property)
			return
		end
		fireSignal(state, "prop:" .. property)
		if property == "Value" then
			fireSignal(state, "Changed", state.values.Value)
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
			inputActions.changed(object, property, next(state.children) ~= nil)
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
		elseif Names.of(value) ~= "Vector3" or Names.of(state.values.CFrame) ~= "CFrame" then
			return nil
		end
		local current = FrameTypes.expect(state.values.CFrame, 1)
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
		local values, class = state.values, state.class.properties
		if values.CFrame == frame then
			return {}
		end
		local turned: { [string]: unknown } = { CFrame = frame, Position = frame.Position }
		for name, angle in ANGLES do
			local x, y, z = angle.read(frame)
			turned[name] = VectorTypes.Vector3.new(math.deg(x) + 0, math.deg(y) + 0, math.deg(z) + 0)
		end
		local changes: { string } = {}
		for _, name in if part then PART_POSE else ATTACHMENT_POSE do
			if class[name] ~= nil and (part or name == key or values[name] ~= turned[name]) then
				values[name] = turned[name]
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
				else FrameTypes.expect(state.values.CFrame, 1)
			if key == "WorldPosition" then
				localFrame = localFrame.Rotation + basis:PointToObjectSpace(VectorTypes.expect3(value, 1))
			end
			assign(object, state, "CFrame", localFrame)
			changed(object, state, key)
			return
		end
		local selecting = key == "SelectedObject" and state.className == "GuiService"
		local previous = if selecting then state.values[key] else nil
		local posed = pose(state, key, value)
		if posed then
			for _, name in posed do
				changed(object, state, name)
			end
			return
		end
		local coupled: string? = nil
		if key == "IgnoreGuiInset" and type(value) == "boolean" and isA(state.className, "ScreenGui") then
			local insets = EnumTypes.itemValue(state.values.ScreenInsets)
			local family = if insets then insets.EnumType else nil
			local replacement = if family
				then family:FromName(if value then "DeviceSafeInsets" else "CoreUISafeInsets")
				else nil
			if replacement and replacement ~= insets then
				state.values.ScreenInsets = replacement
				coupled = "ScreenInsets"
			end
		end
		state.values[key] = value
		if state.withheld ~= nil then
			state.withheld[key] = nil
		end
		changed(object, state, key)
		if state.class.properties.TextScaled ~= nil and state.class.properties.TextWrapped ~= nil then
			if key == "TextScaled" and value == true and state.values.TextWrapped ~= true then
				assign(object, state, "TextWrapped", true)
			elseif key == "TextWrapped" and value == false and state.values.TextScaled == true then
				assign(object, state, "TextScaled", false)
			end
		end
		if selecting then
			local old = findState(previous)
			if old ~= nil and not old.destroyed and old.values.Selectable ~= false then
				fireSignal(old, "SelectionLost")
			end
			local selected = findState(value)
			if selected ~= nil and not selected.destroyed and selected.values.Selectable ~= false then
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
			for _, child in stateOf(current).children do
				visit(child)
			end
		end
		visit(object)
		return objects
	end

	local function upward(object: Instance): { Instance }
		local objects: { Instance } = {}
		local function visit(current: Instance)
			for _, child in stateOf(current).children do
				visit(child)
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
		local objects = subtree(object)
		local leaving = ancestors(previous)
		local joining = ancestors(parent)
		while #leaving > 0 and #joining > 0 and leaving[#leaving] == joining[#joining] do
			table.remove(leaving)
			table.remove(joining)
		end
		for _, descendant in objects do
			stateOf(descendant).removing = true
		end
		for _, descendant in objects do
			for _, ancestor in leaving do
				fireSignal(stateOf(ancestor), "DescendantRemoving", descendant)
			end
		end
		if previous ~= nil then
			local siblings = stateOf(previous).children
			local index = table.find(siblings, object)
			if index ~= nil then
				table.remove(siblings, index)
			end
		end
		state.parent = parent
		if parent ~= nil then
			table.insert(stateOf(parent).children, object)
		end
		for _, descendant in objects do
			local descendantState = stateOf(descendant)
			descendantState.removing = false
			for _, ancestor in leaving do
				descendantState.ancestryOrders[ancestor] = nil
			end
			if #joining > 0 then
				ancestryOrder += 1
				for _, ancestor in joining do
					descendantState.ancestryOrders[ancestor] = ancestryOrder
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
		for _, descendant in upward(object) do
			fireSignal(stateOf(descendant), "AncestryChanged", object, parent)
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
		for _, child in table.clone(state.children) do
			destroy(child, stateOf(child))
		end
		state.destroyed = true
		alive -= 1
		if inputActions then
			inputActions.released(object)
		end
		for _, signal in state.signals do
			signal:DisconnectAll()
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
				local override = state.doubles[key]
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
		local state = stateOf(object)
		local plain = plainReads[state.className]
		if plain ~= nil and plain[key] and state.doubles[key] == nil then
			return valueOf(state, key)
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
			and state.doubles[key] == nil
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
			and state.doubles[key] == nil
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
		local override = state.doubles[key]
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
		if state.class.properties[key] ~= nil or state.extras[key] then
			return valueOf(state, key)
		end
		for _, child in state.children do
			if stateOf(child).values.Name == key then
				return child
			end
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
			local former = state.doubles[key]
			if former and former.release then
				former.release()
			end
			state.doubles[key] = nil
			if value ~= nil then
				local context = scheduler.context()
				local entry: Types.Override =
					{ handler = Vm.value(value), previous = nil, active = true, context = context }
				entry.release = scheduler.own(context, function()
					entry.context = nil
					entry.handler = Vm.value(callbackGone)
				end)
				state.doubles[key] = entry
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
				state.doubles[key] = { handler = Vm.value(value), previous = nil, active = true }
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
		if state.values[key] == value then
			return
		end
		if not declared then
			state.extras[key] = true
		end
		assign(object, state, key, value)
	end

	local objectMetatable = {
		__index = readMember,
		__newindex = operation(writeMember),
		__tostring = function(object: Instance): string
			local state = stateOf(object)
			local name = state.values.Name
			return if type(name) == "string" then name else state.className
		end,
	}

	local minted: unknown
	local mint: { Instance } = setmetatable({}, {
		__index = function(): unknown
			return minted
		end,
	})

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
		local values: { [string]: unknown } = defaultsOf(className, class)
		local storage: Storage = {}
		minted = setmetatable(storage, objectMetatable)
		local object = mint[1]
		minted = nil
		Names.register(object, if class.instance then "Instance" else "Object")
		local state: State = {
			owner = stateKey,
			object = object,
			className = className,
			class = class,
			values = values,
			children = {},
			ancestryOrders = {},
			attributes = {},
			tags = {},
			signals = {},
			signalFires = {},
			extras = {},
			doubles = {},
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
		local current = if #createHooks > 1 then table.clone(createHooks) else createHooks
		for index = 1, #current do
			local entry = current[index]
			if entry.connected then
				entry.callback(object)
			end
		end
		local initial: { [unknown]: unknown } = props or {}
		for key, value in initial do
			if type(key) == "string" and key ~= "Parent" then
				object[key] = value
			end
		end
		for index = 1, #initial do
			local child = initial[index]
			if isObject(child) then
				assertInstance(child).Parent = object
			end
		end
		if props ~= nil and props.Parent ~= nil then
			object.Parent = instanceOf(props.Parent)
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
		return doubleHandler(state.doubles[member]) ~= nil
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
			if previous or next(state.doubles) or next(state.extras) then
				added = {}
				for member, method in methods do
					if not (previous and previous[member]) and not state.doubles[member] then
						assert(not state.extras[member], "a property cannot be a method double")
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
		assert(metatableOf(object) == objectMetatable, "object must belong to this environment")
		local state = stateOf(object)
		if state.class.instance then
			destroy(state.object, state)
		elseif not state.destroyed then
			state.destroyed = true
			alive -= 1
			for _, signal in state.signals do
				signal:DisconnectAll()
			end
			table.clear(state.doubles)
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
		return table.clone(stateOf(object).children)
	end
	environment.parentOf = function(object: Instance): Instance?
		return stateOf(object).parent
	end
	environment.isA = function(object: Object, className: string): boolean
		return isA(stateOf(object).className, className)
	end
	environment.nameOf = function(object: Instance): string
		local name = stateOf(object).values.Name
		return if type(name) == "string" then name else stateOf(object).className
	end
	environment.hasTag = function(object: Instance, tag: string): boolean
		return stateOf(object).tags[tag] == true
	end
	environment.childWhichIsA = function(object: Instance, className: string): Instance?
		for _, child in stateOf(object).children do
			if isA(stateOf(child).className, className) then
				return child
			end
		end
		return nil
	end
	environment.isPropertyModified = function(object: Instance, property: string): boolean
		local state = stateOf(object)
		if state.class.properties[property] == nil then
			memberError(state, property)
		end
		return state.values[property] ~= defaultValueOf(state.className, state.class, property)
	end
	environment.descendantOrderOf = function(ancestor: Instance, object: Instance): number?
		return stateOf(object).ancestryOrders[ancestor]
	end
	environment.propertyOf = function(object: Object, key: string): unknown
		local state = stateOf(object)
		return if state.class.access[key] == "callback" then doubleHandler(state.doubles[key]) else valueOf(state, key)
	end
	environment.callbackContext = function(object: Object, key: string): unknown
		local entry = stateOf(object).doubles[key]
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
		for tag in stateOf(object).tags do
			table.insert(tags, tag)
		end
		table.sort(tags)
		return tags
	end
	setTag = function(object: Instance, tag: string, present: boolean)
		local state = stateOf(object)
		assert(type(tag) == "string" and type(present) == "boolean", "invalid tag mutation")
		if (state.tags[tag] == true) == present then
			return
		end
		touch()
		if present then
			state.tags[tag] = true
		else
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
		return stateOf(object).attributes[name]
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
		if state.values[key] == value then
			return
		end
		if not declared then
			state.extras[key] = true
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
		state.withheld, state.values[key] = withheld, nil
		publishing = true
		changed(object, state, key)
	end
	environment.touch = touch
	environment.layoutStamp = function(object: Instance): number
		return layoutStamps[object] or 0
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
			or state.extras[name]
		then
			error(("%s of %s is a property or event and cannot be a method double"):format(name, describe(state)), 2)
		end
		local entry: Types.Override = { handler = Vm.value(handler), previous = state.doubles[name], active = true }
		state.doubles[name] = entry
		return function()
			if not entry.active then
				return
			end
			entry.active = false
			entry.handler = nil
			entry.bound = nil
			if state.doubles[name] == entry then
				local previous = entry.previous
				while previous ~= nil and not previous.active do
					previous = previous.previous
				end
				state.doubles[name] = previous
				entry.previous = nil
			end
		end
	end
	environment.snapshot = function(object: Instance): Snapshot
		local function walk(current: Instance): Snapshot
			local state = stateOf(current)
			local properties: { [string]: unknown } = {}
			for key, value in state.values do
				if key ~= "Name" then
					properties[key] = value
				end
			end
			local children: { Snapshot } = {}
			for _, child in state.children do
				table.insert(children, walk(child))
			end
			return {
				className = state.className,
				name = state.values.Name,
				properties = properties,
				attributes = table.clone(state.attributes),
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
		for key, value in state.values do
			if value ~= defaultValueOf(state.className, state.class, key) then
				properties[key] = value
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
			attributes = table.clone(state.attributes),
			tags = environment.tagsOf(object),
			hidden = concealed,
			worldPivotSet = state.worldPivotSet,
		}
	end
	environment.replaceAttributes = function(object: Instance, attributes: { [string]: unknown })
		stateOf(object).attributes = table.clone(attributes)
		stampDown(object)
	end
	environment.adopt = function(facts: Types.Facts): Instance
		local object = newObject(facts.className, nil, false, true)
		local state = stateOf(object)
		for key, value in facts.properties do
			state.values[key] = value
			if state.class.properties[key] == nil then
				state.extras[key] = true
			end
		end
		for name, value in facts.attributes do
			state.attributes[name] = value
		end
		for _, tag in facts.tags do
			state.tags[tag] = true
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
		for _, signal in stateOf(object).signals do
			total += meters[signal].connections()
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
	if type(value) == "userdata" then
		return Names.fields(value)[key]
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
