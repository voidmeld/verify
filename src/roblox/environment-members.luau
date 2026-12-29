--!strict

local Nodes = require "./environment-nodes"
local createDoubles = require "./environment-doubles"
local createMethods = require "./environment-methods"
local Types = require "./environment-types"
local Vm = require "./value"

type Instance = Types.Instance
type Object = Types.Object
type State = Types.State

local objectStates = Nodes.states
local instanceOf, describe, memberError, valueOf = Nodes.instanceOf, Nodes.describe, Nodes.memberError, Nodes.valueOf
local readProp = Types.readProp
local NIL_OVERRIDE = Types.NIL_OVERRIDE

type Operator = <A..., R...>(body: (A...) -> R...) -> (A...) -> R...

local function callbackGone(): never
	error(Types.CALLBACK_GONE, 0)
end

local function create(
	parts: createMethods.Parts,
	doubles: createDoubles.Doubles,
	operation: Operator,
	universal: (Instance, State, string) -> unknown
)
	local settings, scheduler = parts.settings, parts.scheduler
	local plainReads, isA, computedEntry = parts.model.plainReads, parts.model.isA, parts.model.computedEntry
	local computedFor, writableComputed = parts.model.computedFor, parts.model.writableComputed
	local owner, stateOf = parts.nodes.owner, parts.nodes.stateOf
	local childNamed, signalFor = parts.nodes.childNamed, parts.nodes.signalFor
	local armed, inject = parts.hooks.armed, parts.hooks.inject
	local assign, setPublishing = parts.changes.assign, parts.changes.setPublishing
	local setParent = parts.tree.setParent
	local memberMethod, setDouble = doubles.memberMethod, doubles.set
	local function undoubled(state: State, key: string): boolean
		return state.doubles == nil or state.doubles[key] == nil
	end

	local function resolveMethod(object: Instance, state: State, key: string): Types.InstanceMethod?
		local default = if state.defaults then state.defaults[key] else nil
		if default then
			return operation(function(_self: Object, ...: unknown): ...unknown
				return default(object, ...)
			end)
		end
		if type(state.class.methods[key]) ~= "function" then
			local builtin = Vm.value(universal(object, state, key))
			if type(builtin) == "function" then
				return if key == "IsA" then builtin else operation(builtin)
			end
		end
		local method = memberMethod(object, state, key)
		return if method ~= nil then operation(method) else nil
	end

	local function readMember(object: Instance, key: string): unknown
		local found = objectStates[object]
		local state = if found ~= nil and found.owner == owner then found else stateOf(object)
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
			and undoubled(state, key)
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
			and undoubled(state, key)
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
			local resolved = resolveMethod(object, state, key)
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

	local function store(object: Instance, state: State, key: string, value: unknown, action: "set" | "poke")
		if
			settings.validateProperty ~= nil
			and settings.validateProperty(state.className, key, value, action) == false
		then
			return
		end
		if key == "WorldPivot" and isA(state.className, "Model") then
			state.worldPivotSet = true
		end
		if readProp(state, key) == value then
			return
		end
		if state.class.properties[key] == nil then
			Nodes.declareExtra(state, key)
		end
		assign(object, state, key, value)
	end

	local function writeMember(object: Instance, key: string, value: unknown)
		local state = stateOf(object)
		if not state.class.instance and (key == "Name" or key == "Archivable") then
			memberError(state, key)
		end
		local access = state.class.access[key]
		if access == "callback" then
			local former = if state.doubles ~= nil then state.doubles[key] else nil
			if former then
				if former.release then
					former.release()
				end
				setDouble(state, key, nil)
			end
			if value ~= nil then
				local context = scheduler.context()
				local entry: Types.Override =
					{ handler = Vm.value(value), previous = nil, active = true, context = context }
				entry.release = scheduler.own(context, function()
					entry.context = nil
					entry.handler = Vm.value(callbackGone)
				end)
				setDouble(state, key, entry)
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
				setDouble(state, key, { handler = Vm.value(value), previous = nil, active = true })
				return
			end
			if settings.undeclaredWrites ~= true or isEvent or key == "ClassName" or type(value) == "function" then
				memberError(state, key)
			end
		end
		if armed.setProperty then
			inject("setProperty", state, nil, object, key, value)
		end
		store(object, state, key, value, "set")
	end

	local poke = operation(function(object: Instance, key: string, value: unknown)
		local state = stateOf(object)
		local getter, writable = computedEntry(state.className, key)
		if not writable and getter ~= nil then
			error(("%s is computed on %s"):format(key, describe(state)), 3)
		end
		if state.class.properties[key] == nil and not writable and settings.undeclaredWrites ~= true then
			memberError(state, key)
		end
		store(object, state, key, value, "poke")
	end)

	return {
		read = readMember,
		write = operation(writeMember),
		poke = poke,
		publish = function(object: Instance, key: string, value: unknown)
			setPublishing(true)
			poke(object, key, value)
			setPublishing(false)
		end,
		method = function(object: Object, name: string): Types.InstanceMethod
			local method =
				Vm.value(readMember(assert(objectStates[object], "expected a simulated Object").object, name))
			assert(type(method) == "function", "expected a simulated method: " .. name)
			return method
		end,
	}
end

return create
