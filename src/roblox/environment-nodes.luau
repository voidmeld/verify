--!strict

local Names = require "./datatypes/names"
local Types = require "./environment-types"

type Instance = Types.Instance
type Object = Types.Object
type Signal = Types.Signal
type State = Types.State

local readProp = Types.readProp
local objectStates = Names.weak<<unknown, State>>()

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

local function isObject(value: unknown): boolean
	return objectStates[value] ~= nil
end

local function describe(state: State): string
	return ("%s %q"):format(state.className, tostring(readProp(state, "Name")))
end

local function memberError(state: State, key: string): never
	error(("%s is not a valid member of %s"):format(key, describe(state)), 3)
end

local function valueOf(state: State, key: string): unknown
	local value = readProp(state, key)
	if value == nil and state.withheld ~= nil and state.withheld[key] ~= nil then
		error(state.withheld[key], 0)
	end
	return value
end

local function nameOf(state: State): string
	local name = readProp(state, "Name")
	return if type(name) == "string" then name else state.className
end

local function tagsOf(state: State): { string }
	local tags: { string } = {}
	if state.tags ~= nil then
		for tag in state.tags do
			table.insert(tags, tag)
		end
		table.sort(tags)
	end
	return tags
end

local function declareExtra(state: State, key: string)
	local extras: { [string]: boolean } = state.extras or {}
	state.extras = extras
	extras[key] = true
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

local function create(newSignal: (initial: number?) -> Signal)
	local owner = {}

	local function findState(object: unknown): State?
		local state = objectStates[object]
		return if state and state.owner == owner then state else nil
	end

	local function stateOf(object: unknown): State
		local state = objectStates[object]
		assert(state and state.owner == owner, "object must belong to this environment")
		return state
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

	return {
		owner = owner,
		findState = findState,
		stateOf = stateOf,
		childNamed = childNamed,
		signalFor = signalFor,
		fireSignal = fireSignal,
	}
end

export type Nodes = typeof(create(error ""))

return {
	create = create,
	states = objectStates,
	instanceOf = instanceOf,
	assertInstance = assertInstance,
	assertObject = assertObject,
	isObject = isObject,
	describe = describe,
	memberError = memberError,
	valueOf = valueOf,
	nameOf = nameOf,
	tagsOf = tagsOf,
	declareExtra = declareExtra,
}
