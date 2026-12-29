--!strict

local Nodes = require "./environment-nodes"
local Types = require "./environment-types"

type Connection = Types.Connection
type Event = Types.Event
type Instance = Types.Instance
type Operation = Types.Operation
type Hook<A...> = { callback: (A...) -> (), connected: boolean }

local OPERATIONS: { Operation } = { "create", "setProperty", "setAttribute", "setParent", "destroy" }

local function notify<A...>(hooks: { Hook<A...> }, ...: A...)
	local current = if #hooks > 1 then table.clone(hooks) else hooks
	for index = 1, #current do
		local hook = current[index]
		if hook.connected then
			hook.callback(...)
		end
	end
end

local function subscribe<A...>(hooks: { Hook<A...> }, callback: (A...) -> (), released: (() -> ())?): Connection
	local hook = { callback = callback, connected = true }
	table.insert(hooks, hook)
	local connection = { Connected = true }
	function connection.Disconnect(_self: Connection)
		if not hook.connected then
			return
		end
		hook.connected = false
		connection.Connected = false
		local index = table.find(hooks, hook)
		if index ~= nil then
			table.remove(hooks, index)
		end
		if released then
			released()
		end
	end
	return connection
end

local function channel<A...>(): ((A...) -> (), (callback: (A...) -> ()) -> Connection)
	local hooks: { Hook<A...> } = {}
	return function(...: A...)
		if #hooks > 0 then
			notify(hooks, ...)
		end
	end, function(callback: (A...) -> ()): Connection
		return subscribe(hooks, callback)
	end
end

local function chosen<T>(names: { T }?): { [T]: boolean }?
	if names == nil then
		return nil
	end
	local set: { [T]: boolean } = {}
	for _, name in names do
		set[name] = true
	end
	return set
end

local function create()
	local failures: { [string]: number } = {}
	local observing: { [Operation]: number } = {}
	local observers: { Hook<(Operation, string?, () -> Event)> } = {}
	local cloned, onClone = channel<<(Instance, Instance, (Instance) -> Instance)>>()
	local creations: { Hook<(Types.Object)> } = {}
	local mutations: { Hook<(Instance, Types.Mutation, string)> } = {}
	local handlerFailed, onHandlerError = channel<<(string)>>()
	local memberWrites: { [string]: { Hook<(Instance, string)> } } = {}

	local armed: { [Operation]: boolean } = {}
	local function arm(operation: Operation)
		armed[operation] = (observing[operation] or 0) > 0 or (failures[operation] or 0) > 0
	end

	local function inject(
		operation: Operation,
		state: Types.State?,
		subject: string?,
		object: Instance,
		member: string?,
		value: unknown
	)
		local remaining = failures[operation] or 0
		local failing = remaining > 0
		local event: Event? = nil
		notify(observers, operation, member, function(): Event
			local shared: Event = event
				or {
					operation = operation,
					subject = subject or Nodes.describe(assert(state)),
					member = member,
					injected = failing,
					object = object,
					value = value,
				}
			event = shared
			return shared
		end)
		if failing then
			failures[operation] = remaining - 1
			arm(operation)
			error(("environment: injected failure in %s"):format(operation), 0)
		end
	end

	local function observe(listener: (event: Event) -> (), filter: Types.ObserveFilter?): Connection
		local operations = chosen(if filter then filter.operations else nil)
		local members = chosen(if filter then filter.members else nil)
		local function selects(operation: Operation): boolean
			return operations == nil or operations[operation] == true
		end
		local function count(change: number)
			for _, operation: Operation in OPERATIONS do
				if selects(operation) then
					observing[operation] = (observing[operation] or 0) + change
					arm(operation)
				end
			end
		end
		count(1)
		return subscribe(observers, function(operation: Operation, member: string?, event: () -> Event)
			if selects(operation) and (members == nil or member ~= nil and members[member]) then
				listener(event())
			end
		end, function()
			count(-1)
		end)
	end

	local function onMemberWrite(members: { string }, callback: (Instance, string) -> ()): Connection
		local connections: { Connection } = {}
		for _, member in members do
			local hooks = memberWrites[member] or {}
			memberWrites[member] = hooks
			table.insert(connections, subscribe(hooks, callback))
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

	return {
		notify = notify,
		armed = armed,
		inject = inject,
		observe = observe,
		memberWrites = memberWrites,
		onMemberWrite = onMemberWrite,
		cloned = cloned,
		onClone = onClone,
		creations = creations,
		onCreate = function(hook: Types.CreateHook): Connection
			return subscribe(creations, hook)
		end,
		mutations = mutations,
		mutated = function(object: Instance, mutation: Types.Mutation, member: string)
			notify(mutations, object, mutation, member)
		end,
		onMutation = function(hook: Types.MutationHook): Connection
			return subscribe(mutations, hook)
		end,
		handlerFailed = handlerFailed,
		onHandlerError = onHandlerError,
		failNext = function(operation: Operation, times: number?)
			failures[operation] = (failures[operation] or 0) + (times or 1)
			arm(operation)
		end,
		clearFailures = function()
			table.clear(failures)
			for _, operation: Operation in OPERATIONS do
				arm(operation)
			end
		end,
		pendingFailures = function(): number
			local total = 0
			for _, remaining in failures do
				total += remaining
			end
			return total
		end,
	}
end

export type Hooks = typeof(create())

return create
