--!strict

local Names = require "./datatypes/names"
local Scheduler = require "./scheduler"
local Vm = require "./value"

export type Connection = { Connected: boolean, Disconnect: (self: Connection) -> () }

export type Signal<A... = ...unknown> = {
	Connect: (self: Signal<A...>, handler: (A...) -> ()) -> Connection,
	Wait: (self: Signal<A...>) -> A...,
	Once: (self: Signal<A...>, handler: (A...) -> ()) -> Connection,
	Fire: (self: Signal<A...>, A...) -> (),
	DisconnectAll: (self: Signal<A...>) -> (),
}

export type Method<A... = ...unknown, R... = ...unknown> = (A...) -> R...
export type InstanceMethod = (Object, ...unknown) -> ...unknown
export type Object = {
	ClassName: string,
	IsA: (Object, string) -> boolean,
	GetPropertyChangedSignal: (Object, string) -> Signal<()>,
	Changed: Signal<string>,
}
export type Instance = {
	[string]: unknown,
	ClassName: string,
	Name: unknown,
	Parent: Instance?,
	Destroy: (Instance) -> (),
	Clone: (Instance) -> Instance?,
	AddTag: (Instance, string) -> (),
	RemoveTag: (Instance, string) -> (),
	HasTag: (Instance, string) -> boolean,
	GetTags: (Instance) -> { string },
	ClearAllChildren: (Instance) -> (),
	GetChildren: (Instance) -> { Instance },
	GetDescendants: (Instance) -> { Instance },
	FindFirstChild: (Instance, string, boolean?) -> Instance?,
	WaitForChild: (Instance, string, number?) -> Instance?,
	FindFirstChildOfClass: (Instance, string) -> Instance?,
	FindFirstChildWhichIsA: (Instance, string, boolean?) -> Instance?,
	FindFirstAncestorOfClass: (Instance, string) -> Instance?,
	FindFirstAncestorWhichIsA: (Instance, string) -> Instance?,
	FindFirstAncestor: (Instance, string) -> Instance?,
	GetFullName: (Instance) -> string,
	IsA: (Object, string) -> boolean,
	IsDescendantOf: (Instance, Instance) -> boolean,
	IsAncestorOf: (Instance, Instance) -> boolean,
	SetAttribute: (Instance, string, unknown) -> (),
	GetAttribute: (Instance, string) -> unknown,
	GetAttributes: (Instance) -> { [string]: unknown },
	GetPropertyChangedSignal: (Object, string) -> Signal<()>,
	GetAttributeChangedSignal: (Instance, string) -> Signal<()>,
	ResetPropertyToDefault: (Instance, string) -> (),
	IsPropertyModified: (Instance, string) -> boolean,
	Changed: Signal<string>,
	ChildAdded: Signal<Instance>,
	ChildRemoved: Signal<Instance>,
	DescendantAdded: Signal<Instance>,
	DescendantRemoving: Signal<Instance>,
	AncestryChanged: Signal<Instance, Instance?>,
	Destroying: Signal<()>,
	AttributeChanged: Signal<string>,
	StyledPropertiesChanged: Signal<()>,
}
export type Snapshot = {
	className: string,
	name: unknown,
	properties: { [string]: unknown },
	attributes: { [string]: unknown },
	children: { Snapshot },
}

export type ClassSpec<P = { [string]: unknown }, M = { [string]: unknown }> = {
	super: string?,
	creatable: boolean?,
	properties: P?,
	events: { string }?,
	methods: M?,
	access: { [string]: "read" | "write" | "none" | "callback" }?,
}

export type DefineOptions = { replace: boolean? }

export type Limits = { attributeNameLength: number?, attributeStringLength: number? }

export type HandlerErrors = "collect" | "raise"

export type Options<P = { [string]: unknown }, M = { [string]: unknown }, F = { [string]: unknown }> = {
	defaultProperty: ((className: string, property: string, fallback: unknown) -> unknown)?,
	validateProperty: ((className: string, property: string, value: unknown, operation: "set" | "poke") -> ...unknown)?,
	handlerErrors: HandlerErrors?,
	computed: { [string]: Computed }?,
	computedDependents: { [string]: { string } }?,
	undeclaredWrites: boolean?,
	undeclaredReads: ("raise" | "nil")?,
	functionDoubles: boolean?,
	classes: { [string]: ClassSpec<P, M> }?,
	builtins: boolean?,
	fakes: F?,
	limits: Limits?,
	scheduler: Scheduler.Scheduler?,
}

export type Computed = ((object: Instance) -> unknown) | { get: (object: Instance) -> unknown, writable: boolean? }

export type Operation = "create" | "setProperty" | "setAttribute" | "setParent" | "destroy"

export type Event = {
	operation: Operation,
	subject: string,
	member: string?,
	injected: boolean,
	object: Instance,
	value: unknown,
}

export type ObserveFilter = { operations: { Operation }?, members: { string }? }

export type CloneHook = (source: Instance, copy: Instance, remap: (Instance) -> Instance) -> ()
export type CreateHook = (object: Object) -> ()
export type Mutation = "property" | "attribute" | "tag" | "parent" | "destroy" | "hidden"
export type Restore = (target: Environment, counterpart: Instance, map: (Instance) -> Instance?) -> ()
export type Hidden = (object: Instance) -> Restore?
export type MutationHook = (object: Instance, mutation: Mutation, member: string) -> ()
export type Facts = {
	className: string,
	properties: { [string]: unknown },
	attributes: { [string]: unknown },
	tags: { string },
	hidden: { [string]: Restore },
	worldPivotSet: boolean?,
}

export type SignalHandle = { fire: (...unknown) -> (), connections: () -> number, fires: () -> number }

export type Environment = {
	root: Instance,
	heartbeat: Signal<number>,
	tweens: Signal<number>,
	tagChanged: Signal<Instance, string, boolean>,
	scheduler: Scheduler.Scheduler,
	task: {
		spawn: <A..., R...>(callback: Scheduler.Task<A..., R...>, A...) -> thread,
		defer: <A..., R...>(callback: Scheduler.Task<A..., R...>, A...) -> thread,
		delay: <A..., R...>(seconds: number, callback: Scheduler.Task<A..., R...>, A...) -> thread,
		wait: (seconds: number?) -> number,
		cancel: (thread: thread) -> (),
	},
	errors: { string },
	defineClass: (className: string, spec: ClassSpec, options: DefineOptions?) -> (),
	fake: <A..., R...>(member: string, handler: (Instance, A...) -> R...) -> (),
	provideModifierKeys: (provider: (modifier: string) -> boolean) -> () -> (),
	scopeMethods: (classes: { [string]: { [string]: unknown } }) -> ((Object) -> (), () -> ()),
	hasFake: (object: Instance, member: string) -> boolean,
	fakeOn: <O, A..., R...>(object: O, name: string, handler: (O, A...) -> R...) -> () -> (),
	createInstance: (className: string, props: { [unknown]: unknown }?) -> Instance,
	createEngineInstance: (className: string, props: { [unknown]: unknown }?) -> Instance,
	createEngineObject: (className: string, props: { [unknown]: unknown }?) -> Object,
	releaseObject: (object: Object) -> (),
	snapshot: (object: Instance) -> Snapshot,
	newSignal: <A...>() -> Signal<A...>,
	connect: (signal: unknown, handler: (...unknown) -> ()) -> Connection,
	connectFirst: (signal: unknown, handler: (...unknown) -> ()) -> Connection,
	step: (seconds: number) -> (),
	now: () -> number,
	childrenOf: (object: Instance) -> { Instance },
	parentOf: (object: Instance) -> Instance?,
	isA: (object: Object, className: string) -> boolean,
	nameOf: (object: Instance) -> string,
	hasTag: (object: Instance, tag: string) -> boolean,
	childWhichIsA: (object: Instance, className: string) -> Instance?,
	isPropertyModified: (object: Instance, property: string) -> boolean,
	descendantOrderOf: (ancestor: Instance, object: Instance) -> number?,
	propertyOf: (object: Object, key: string) -> unknown,
	storedOf: (object: Object, key: string) -> unknown,
	authoredOf: (object: Instance, property: string) -> (unknown, boolean),
	callbackContext: (object: Object, key: string) -> unknown,
	method: (object: Object, name: string) -> InstanceMethod,
	event: (object: Object, name: string) -> Signal,
	assertInstance: (unknown) -> Instance,
	assertObject: (unknown) -> Object,
	defaultPropertyOf: (object: Instance, key: string) -> unknown,
	defaultClassProperty: (className: string, key: string) -> unknown,
	tagsOf: (object: Instance) -> { string },
	setTag: (object: Instance, tag: string, present: boolean) -> (),
	attributeOf: (object: Instance, name: string) -> unknown,
	isAlive: (object: Object) -> boolean,
	liveObjects: () -> number,
	liveConnections: () -> number,
	poke: (object: Instance, key: string, value: unknown) -> (),
	fire: (object: Instance, event: string, ...unknown) -> (),
	failNext: (operation: Operation, times: number?) -> (),
	clearFailures: () -> (),
	pendingFailures: () -> number,
	observe: (listener: (event: Event) -> (), filter: ObserveFilter?) -> Connection,
	publish: (object: Instance, key: string, value: unknown) -> (),
	publishTogether: (publish: () -> ()) -> (),
	withhold: (object: Instance, key: string, reason: string) -> (),
	touch: () -> (),
	revision: () -> (number, number),
	layoutStamp: (Instance) -> number,
	layoutEpoch: () -> number,
	invalidateLayout: (Instance?) -> (),
	stampLayout: (Instance) -> (),
	onClone: (hook: CloneHook) -> Connection,
	onCreate: (hook: CreateHook) -> Connection,
	onMutation: (hook: MutationHook) -> Connection,
	onHandlerError: (hook: (message: string) -> ()) -> Connection,
	hide: (name: string, read: Hidden) -> (),
	hiddenChanged: (object: Instance, name: string) -> (),
	hiddenOf: (object: Instance, name: string) -> Restore?,
	factsOf: (object: Instance) -> Facts,
	adopt: (facts: Facts) -> Instance,
	replaceAttributes: (object: Instance, attributes: { [string]: unknown }) -> (),
	onMemberWrite: (members: { string }, callback: (Instance, string) -> ()) -> Connection,
	signalOf: (object: Instance, event: string) -> SignalHandle,
	connectionsOf: <A...>(signal: Signal<A...>) -> number,
	firesOf: <A...>(signal: Signal<A...>) -> number,
	connectionsOfInstance: (object: Instance) -> number,
	listenersOf: (object: Instance, event: string) -> number,
}

export type Resolved = {
	instance: boolean,
	creatable: boolean,
	access: { [string]: "read" | "write" | "none" | "callback" },
	properties: { [string]: unknown },
	events: { [string]: true },
	methods: { [string]: unknown },
}

export type Override = {
	bound: InstanceMethod?,
	handler: Vm.Value?,
	previous: Override?,
	active: boolean,
	context: unknown,
	release: (() -> ())?,
}

export type State = {
	object: Instance,
	owner: {},
	worldPivotSet: boolean?,
	className: string,
	class: Resolved,
	classDefaults: { [string]: unknown },
	values: { [string]: unknown }?,
	children: { Instance }?,
	parent: Instance?,
	parentOrder: number?,
	hotFires: number?,
	layoutStamp: number?,
	downStamp: number?,
	ancestryOrders: { [Instance]: number }?,
	attributes: { [string]: unknown }?,
	tags: { [string]: boolean }?,
	signals: { [string]: Signal }?,
	signalFires: { [string]: number }?,
	withheld: { [string]: string }?,
	extras: { [string]: boolean }?,
	doubles: { [string]: Override }?,
	defaults: { [string]: InstanceMethod }?,
	bound: { [string]: unknown }?,
	nameIndex: ({ [string]: Instance } | false)?,
	destroyed: boolean,
	destroying: boolean,
	removing: boolean,
}

local NIL_OVERRIDE = {}
local states = Names.weak<<unknown, State>>()

local function forgetNames(state: State)
	if state.nameIndex ~= nil then
		state.nameIndex = nil
	end
end

local function readProp(state: State, key: string): unknown
	local overrides = state.values
	if overrides ~= nil then
		local value = overrides[key]
		if value ~= nil then
			return if value == NIL_OVERRIDE then nil else value
		end
	end
	return state.classDefaults[key]
end

local function writeProp(state: State, key: string, value: unknown)
	if key == "Name" and state.parent ~= nil then
		forgetNames(states[state.parent])
	end
	local overrides = state.values
	if overrides == nil then
		local created: { [string]: unknown } = {}
		state.values = created
		overrides = created
	end
	assert(overrides ~= nil)
	if value == nil and state.classDefaults[key] ~= nil then
		overrides[key] = NIL_OVERRIDE
	else
		overrides[key] = value
	end
end

return {
	CALLBACK_GONE = "Script that implemented this callback has been destroyed while calling async callback",
	NIL_OVERRIDE = NIL_OVERRIDE,
	states = states,
	forgetNames = forgetNames,
	readProp = readProp,
	writeProp = writeProp,
}
