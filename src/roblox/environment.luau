--!strict

local Classes = require "./environment-classes"
local Model = require "./environment-model"
local Nodes = require "./environment-nodes"
local Scheduler = require "./scheduler"
local Types = require "./environment-types"
local Names = require "./datatypes/names"
local Vm = require "./value"
local createChanges = require "./environment-changes"
local createDoubles = require "./environment-doubles"
local createFacts = require "./environment-facts"
local createHooks = require "./environment-hooks"
local createMembers = require "./environment-members"
local createMethods = require "./environment-methods"
local createSignals = require "./environment-signals"
local createTree = require "./environment-tree"
local AudioFakes = require "./audio-fakes"
local HapticFakes = require "./haptic-fakes"
local InputActionFakes = require "./input-action-fakes"
local InputIndex = require "./input-index"
local MessagingFakes = require "./messaging-fakes"
local PlayerFakes = require "./player-fakes"
local SpatialFakes = require "./spatial-fakes"
local SpatialQueryFakes = require "./spatial-query-fakes"
local TeleportFakes = require "./teleport-fakes"
local TweenFakes = require "./tween-fakes"
local Shape = require "../core/shape"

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
type State = Types.State
type Storage = { [{}]: State }

local metatableOf: (unknown) -> unknown = getmetatable
local assertInstance, instanceOf = Nodes.assertInstance, Nodes.instanceOf
local memberError, objectStates = Nodes.memberError, Nodes.states
local mint = Names.lens<<Instance>>()

local function checkOptions(settings: Options)
	local handlerErrors, undeclaredReads = settings.handlerErrors, settings.undeclaredReads
	if handlerErrors ~= nil and handlerErrors ~= "collect" and handlerErrors ~= "raise" then
		error('handlerErrors must be "collect" or "raise"', 3)
	end
	if undeclaredReads ~= nil and undeclaredReads ~= "raise" and undeclaredReads ~= "nil" then
		error('undeclaredReads must be "raise" or "nil"', 3)
	end
end

local function create(options: Options?): Environment
	local settings: Options = options or {}
	checkOptions(settings)
	local fakes: { [string]: unknown } = PlayerFakes.defaults(assertInstance)
	local initialFakes: { [string]: unknown } = settings.fakes or {}
	local errors: { string } = {}
	local scheduler = settings.scheduler or Scheduler.create()
	local model = Model(settings)
	local hooks = createHooks()
	local signals = createSignals(scheduler, errors, settings.handlerErrors == "raise", hooks.handlerFailed)
	local newSignal, operation, meters = signals.newSignal, signals.operation, signals.meters
	local nodes = Nodes.create(newSignal)
	local stateOf, signalFor = nodes.stateOf, nodes.signalFor
	local changes = createChanges(settings, model, nodes, hooks)
	local tree = createTree(settings, nodes, hooks, changes)
	local doubles = createDoubles(model, nodes, fakes)
	local tagChanged: Signal<Instance, string, boolean> = newSignal()
	local root: Instance
	local newObject: (className: string, props: { [unknown]: unknown }?, isRoot: boolean, engineOwned: boolean?) -> Instance

	local function setTag(object: Instance, tag: string, present: boolean)
		local state = stateOf(object)
		assert(type(tag) == "string" and type(present) == "boolean", "invalid tag mutation")
		if (state.tags ~= nil and state.tags[tag] == true) == present then
			return
		end
		changes.touch()
		local tags: { [string]: boolean } = state.tags or {}
		state.tags = tags
		tags[tag] = if present then true else nil
		changes.stampDown(object)
		hooks.mutated(object, "tag", tag)
		tagChanged:Fire(object, tag, present)
	end

	local parts: createMethods.Parts = {
		settings = settings,
		scheduler = scheduler,
		model = model,
		nodes = nodes,
		hooks = hooks,
		changes = changes,
		tree = tree,
		setTag = setTag,
		newObject = function(className: string): Instance
			return newObject(className, nil, false)
		end,
		root = function(): Instance
			return root
		end,
	}
	local members = createMembers(parts, doubles, operation, createMethods(parts))

	local function objectToString(object: Instance): string
		return Nodes.nameOf(stateOf(object))
	end
	local instanceMetatable = { __index = members.read, __newindex = members.write, __tostring = objectToString }
	local objectMetatable = table.clone(instanceMetatable)
	Names.registerMeta(instanceMetatable, "Instance")
	Names.registerMeta(objectMetatable, "Object")

	local resolve, sharedDefaults, owner = model.resolve, model.sharedDefaults, nodes.owner
	local armed, creations, born = hooks.armed, hooks.creations, tree.born
	function newObject(
		className: string,
		props: { [unknown]: unknown }?,
		isRoot: boolean,
		engineOwned: boolean?
	): Instance
		local class = resolve(className)
		if class == nil or (not class.creatable or not class.instance) and not isRoot and engineOwned ~= true then
			error(("Unable to create an Instance of type %q"):format(className), 3)
		end
		local cached = sharedDefaults(className, class)
		local values: { [string]: unknown }? = if #cached.fresh > 0 then {} else nil
		for _, key in cached.fresh do
			assert(values)[key] = model.defaultOf(className, class, key)
		end
		local storage: Storage = {}
		local object = mint(setmetatable(storage, if class.instance then instanceMetatable else objectMetatable))
		local state: State = {
			owner = owner,
			object = object,
			className = className,
			class = class,
			classDefaults = cached.values,
			values = values,
			destroyed = false,
			destroying = false,
			removing = false,
		}
		rawset(storage, owner, state)
		objectStates[object] = state
		if armed.create then
			hooks.inject("create", nil, className, object, nil, nil)
		end
		if not isRoot then
			born()
		end
		if #creations > 0 then
			hooks.notify(creations, object)
		end
		if props ~= nil then
			for key, value in props do
				if type(key) == "string" and key ~= "Parent" then
					object[key] = value
				end
			end
			for index = 1, #props do
				local child = props[index]
				if Nodes.isObject(child) then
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
		model.specs.Animator = animator
		local track = table.clone(model.specs.AnimationTrack)
		model.specs.AnimationTrack = track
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

	if model.specs.Folder == nil then
		model.defineClass("Folder", { super = if model.specs.Instance ~= nil then "Instance" else nil })
	end
	root = newObject("Folder", nil, true)

	local facts = createFacts(model, nodes, hooks, changes, function(className: string): Instance
		return newObject(className, nil, false, true)
	end)
	local heartbeat: Signal<number> = newSignal()
	local modifierProvider: ((string) -> boolean)? = nil

	local function meterOf(signal: unknown)
		local meter = meters[signal]
		if meter == nil then
			error("signal was not created by this environment", 3)
		end
		return meter
	end

	local environment: Environment
	environment = {
		root = root,
		heartbeat = heartbeat,
		tweens = heartbeat,
		tagChanged = tagChanged,
		scheduler = scheduler,
		task = {
			spawn = scheduler.spawn,
			defer = scheduler.defer,
			delay = scheduler.delay,
			wait = scheduler.wait,
			cancel = scheduler.cancel,
		},
		errors = errors,
		defineClass = model.defineClass,
		fake = function<A..., R...>(member: string, handler: (Instance, A...) -> R...)
			fakes[member] = handler
		end,
		hasFake = doubles.hasFake,
		scopeMethods = doubles.scopeMethods,
		createInstance = function(className: string, props: { [unknown]: unknown }?): Instance
			return newObject(className, props, false)
		end,
		createEngineInstance = function(className: string, props: { [unknown]: unknown }?): Instance
			local class = resolve(className)
			assert(
				class ~= nil and class.instance,
				"engine Instance creation requires an Instance class: " .. className
			)
			return newObject(className, props, false, true)
		end,
		createEngineObject = function(className: string, props: { [unknown]: unknown }?): Object
			return newObject(className, props, false, true)
		end,
		releaseObject = function(object: Object)
			local mt = metatableOf(object)
			assert(mt == objectMetatable or mt == instanceMetatable, "object must belong to this environment")
			tree.release(object)
		end,
		connect = signals.connect,
		connectFirst = signals.connectFirst,
		newSignal = function<A...>(): Signal<A...>
			return newSignal()
		end,
		step = function(seconds: number)
			scheduler.advance(seconds)
			scheduler.drain(100000)
			heartbeat:Fire(seconds)
			if environment.tweens ~= heartbeat then
				environment.tweens:Fire(seconds)
			end
		end,
		now = scheduler.clock,
		childrenOf = facts.childrenOf,
		parentOf = facts.parentOf,
		isA = facts.isA,
		nameOf = facts.nameOf,
		hasTag = facts.hasTag,
		childWhichIsA = facts.childWhichIsA,
		isPropertyModified = facts.isPropertyModified,
		descendantOrderOf = tree.descendantOrderOf,
		propertyOf = facts.propertyOf,
		storedOf = facts.storedOf,
		authoredOf = facts.authoredOf,
		callbackContext = facts.callbackContext,
		defaultPropertyOf = facts.defaultPropertyOf,
		defaultClassProperty = facts.defaultClassProperty,
		tagsOf = facts.tagsOf,
		setTag = setTag,
		attributeOf = facts.attributeOf,
		isAlive = facts.isAlive,
		liveObjects = tree.liveObjects,
		liveConnections = signals.liveConnections,
		poke = members.poke,
		publish = members.publish,
		publishTogether = changes.publishTogether,
		withhold = changes.withhold,
		touch = changes.touch,
		layoutStamp = changes.layoutStamp,
		layoutEpoch = changes.layoutEpoch,
		invalidateLayout = changes.invalidateLayout,
		stampLayout = changes.stampLayout,
		revision = changes.revision,
		fire = operation(function(object: Instance, event: string, ...: unknown)
			local state = stateOf(object)
			if not state.class.events[event] then
				memberError(state, event)
			end
			nodes.fireSignal(state, event, ...)
		end),
		fakeOn = doubles.fakeOn,
		snapshot = facts.snapshot,
		failNext = hooks.failNext,
		clearFailures = hooks.clearFailures,
		pendingFailures = hooks.pendingFailures,
		observe = hooks.observe,
		onClone = hooks.onClone,
		onCreate = hooks.onCreate,
		onHandlerError = hooks.onHandlerError,
		onMutation = hooks.onMutation,
		hide = facts.hide,
		hiddenChanged = facts.hiddenChanged,
		hiddenOf = facts.hiddenOf,
		factsOf = facts.factsOf,
		replaceAttributes = facts.replaceAttributes,
		adopt = facts.adopt,
		onMemberWrite = hooks.onMemberWrite,
		signalOf = function(object: Instance, event: string): SignalHandle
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
		end,
		assertInstance = assertInstance,
		assertObject = Nodes.assertObject,
		method = members.method,
		event = function(object: Object, name: string): Signal
			local state = stateOf(object)
			assert(state.class.events[name], "expected a simulated event: " .. name)
			return signalFor(state, name)
		end,
		connectionsOf = function<A...>(signal: Signal<A...>): number
			return meterOf(signal).connections()
		end,
		firesOf = function<A...>(signal: Signal<A...>): number
			return meterOf(signal).fires()
		end,
		listenersOf = function(object: Instance, event: string): number
			local state = stateOf(object)
			if not state.class.events[event] then
				memberError(state, event)
			end
			local signal = if state.signals ~= nil then state.signals[event] else nil
			return if signal ~= nil then meters[signal].connections() else 0
		end,
		connectionsOfInstance = function(object: Instance): number
			local total = 0
			local signalsTable = stateOf(object).signals
			if signalsTable ~= nil then
				for _, signal in signalsTable do
					total += meters[signal].connections()
				end
			end
			return total
		end,
		provideModifierKeys = function(provider: (string) -> boolean): () -> ()
			modifierProvider = provider
			return function()
				if modifierProvider == provider then
					modifierProvider = nil
				end
			end
		end,
	}
	SpatialFakes.attach(environment, function(object: Instance): boolean
		return stateOf(object).worldPivotSet == true
	end)
	AudioFakes.attach(environment)
	MessagingFakes.attach(environment)
	TeleportFakes.attach(environment)
	InputIndex.attach(environment)
	changes.attachInputActions(InputActionFakes.attach(environment))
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
	return Shape.fieldOf(value, key)
end

return {
	invoke = Vm.invoke,
	read = read,
	vm = Vm,
	write = Vm.write,
	create = create,
	isInstance = isInstance,
	assertInstance = assertInstance,
	assertObject = Nodes.assertObject,
	typeName = Names.kind,
	BASIC_CLASSES = Classes,
}
