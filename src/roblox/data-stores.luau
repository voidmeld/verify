--!strict

local Names = require "./datatypes/names"
local Types = require "./place-types"
local Vm = require "./value"

type Instance = Types.Instance
type Refuse = (message: string) -> never

local GAPS =
	"unsupported_data_store_value: a table with gaps or mixed keys; store an array without nil, or a dictionary with string keys"

local function named(value: unknown): string
	local name = if type(value) == "number" then tostring(value) else value
	assert(type(name) == "string" and #name > 0 and #name <= 50, "a data store name or key needs 1 to 50 characters")
	return name
end

local function copy(value: unknown, refuse: Refuse, path: { [unknown]: boolean }): unknown
	local kind = Names.kind(value)
	if kind == "number" and (value ~= value or value == math.huge or value == -math.huge) then
		refuse "unsupported_data_store_value: a number that is not finite"
	elseif kind == "boolean" or kind == "number" or type(value) == "string" and utf8.len(value) ~= nil then
		return value
	elseif kind ~= "table" or path[value] then
		error(("104: Can't store %s in DataStore."):format(kind), 0)
	end
	local source, result: { [unknown]: unknown } = Vm.value(value), {}
	assert(type(source) == "table")
	path[value] = true
	local length, count = rawlen(source), 0
	for key, item in next, source do
		count += 1
		if type(key) ~= (if length > 0 then "number" else "string") or type(key) == "number" and key > length then
			refuse(GAPS)
		end
		result[key] = copy(item, refuse, path)
	end
	if length > 0 and count ~= length then
		refuse(GAPS)
	end
	path[value] = nil
	return result
end

local function create(engine: Types.Engine, refuse: Refuse): { [string]: unknown }
	local stores: { [string]: Instance } = {}
	local function open(class: string): Instance
		local values: { [string]: unknown } = {}
		local function read(key: unknown): (unknown, Instance?)
			local value = values[named(key)]
			if value == nil then
				return nil, nil
			end
			local info = if class == "OrderedDataStore" then nil else engine.newInstance("DataStoreKeyInfo", true)
			return copy(value, refuse, {}), info
		end
		local function write(key: unknown, value: unknown)
			if class == "OrderedDataStore" and (type(value) ~= "number" or value % 1 ~= 0) then
				error(("103: Can't allow %s in DataStore."):format(Names.kind(value)), 0)
			end
			values[named(key)] = copy(value, refuse, {})
		end
		local methods: { [string]: (store: Instance, key: unknown, value: unknown) -> ...unknown } = {
			GetAsync = function(_, key)
				return read(key)
			end,
			SetAsync = function(_, key, value)
				write(key, value)
			end,
			UpdateAsync = function(_, key, transform)
				local value: unknown = Vm.invoke(Vm.value(transform), read(key))
				if value == nil then
					return nil
				end
				write(key, value)
				return read(key)
			end,
			IncrementAsync = function(_, key, delta)
				local value, step = read(key) or 0, if delta == nil then 1 else delta
				assert(type(value) == "number" and type(step) == "number", "IncrementAsync needs integers")
				write(key, value + step)
				return read(key)
			end,
			RemoveAsync = function(_, key)
				local value, info = read(key)
				values[named(key)] = nil
				return value, info
			end,
		}
		local store = engine.newInstance(class, true)
		for method, handler in methods do
			if not engine.environment.hasFake(store, method) then
				engine.environment.fakeOn(store, method, handler)
			end
		end
		return store
	end
	local function opener(class: string): (Instance, unknown, unknown) -> Instance
		return function(_service, name, scope)
			local address = ("%s\0%s\0%s"):format(class, named(name), named(if scope == nil then "global" else scope))
			stores[address] = stores[address] or open(class)
			return stores[address]
		end
	end
	local global = opener "GlobalDataStore"
	return {
		GetDataStore = opener "DataStore",
		GetOrderedDataStore = opener "OrderedDataStore",
		GetGlobalDataStore = function(service: Instance): Instance
			return global(service, "global", nil)
		end,
	}
end

return { create = create }
