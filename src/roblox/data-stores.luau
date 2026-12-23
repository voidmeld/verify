--!strict
local Names = require "./datatypes/names"
local Types = require "./place-types"
local Vm = require "./value"

type Inst = Types.Instance
type Refuse = (message: string) -> never

local GAPS =
	"unsupported_data_store_value: a table with gaps or mixed keys; store an array without nil, or a dictionary with string keys"

local function named(v: unknown): string
	local name = if type(v) == "number" then tostring(v) else v
	assert(type(name) == "string" and #name > 0 and #name <= 50, "a data store name or key needs 1 to 50 characters")
	return name
end

local function copy(v: unknown, refuse: Refuse, path: { [unknown]: boolean }): unknown
	local kind = Names.kind(v)
	if kind == "number" and (v ~= v or v == math.huge or v == -math.huge) then
		refuse "unsupported_data_store_value: a number that is not finite"
	elseif kind == "boolean" or kind == "number" or (type(v) == "string" and utf8.len(v) ~= nil) then
		return v
	elseif kind ~= "table" or path[v] then
		error(("104: Can't store %s in DataStore."):format(kind), 0)
	end
	local src, out: { [unknown]: unknown } = Vm.value(v), {}
	assert(type(src) == "table")
	path[v] = true
	local len, count = rawlen(src), 0
	for k, item in next, src do
		count += 1
		if type(k) ~= (if len > 0 then "number" else "string") or (type(k) == "number" and k > len) then
			refuse(GAPS)
		end
		out[k] = copy(item, refuse, path)
	end
	if len > 0 and count ~= len then
		refuse(GAPS)
	end
	path[v] = nil
	return out
end

local function create(engine: Types.Engine, refuse: Refuse): { [string]: unknown }
	local stores: { [string]: Inst } = {}
	local function open(cls: string): Inst
		local values: { [string]: unknown } = {}
		local function read(k: unknown): (unknown, Inst?)
			local v = values[named(k)]
			if v == nil then
				return nil, nil
			end
			return copy(v, refuse, {}),
				if cls == "OrderedDataStore" then nil else engine.newInstance("DataStoreKeyInfo", true)
		end
		local function write(k: unknown, v: unknown)
			if cls == "OrderedDataStore" and (type(v) ~= "number" or v % 1 ~= 0) then
				error(("103: Can't allow %s in DataStore."):format(Names.kind(v)), 0)
			end
			values[named(k)] = copy(v, refuse, {})
		end
		local methods: { [string]: (Inst, unknown, unknown) -> ...unknown } = {
			GetAsync = function(_, k)
				return read(k)
			end,
			SetAsync = function(_, k, v)
				write(k, v)
			end,
			UpdateAsync = function(_, k, fn)
				local v: unknown = Vm.invoke(Vm.value(fn), read(k))
				if v == nil then
					return nil
				end
				write(k, v)
				return read(k)
			end,
			IncrementAsync = function(_, k, delta)
				local v, step = read(k) or 0, if delta == nil then 1 else delta
				assert(type(v) == "number" and type(step) == "number", "IncrementAsync needs integers")
				write(k, v + step)
				return read(k)
			end,
			RemoveAsync = function(_, k)
				local v, info = read(k)
				values[named(k)] = nil
				return v, info
			end,
		}
		local store = engine.newInstance(cls, true)
		for m, fn in methods do
			if not engine.environment.hasFake(store, m) then
				engine.environment.fakeOn(store, m, fn)
			end
		end
		return store
	end
	local function opener(cls: string): (Inst, unknown, unknown) -> Inst
		return function(_, name, scope)
			local addr = ("%s\0%s\0%s"):format(cls, named(name), named(if scope == nil then "global" else scope))
			stores[addr] = stores[addr] or open(cls)
			return stores[addr]
		end
	end
	local global = opener "GlobalDataStore"
	return {
		GetDataStore = opener "DataStore",
		GetOrderedDataStore = opener "OrderedDataStore",
		GetGlobalDataStore = function(s: Inst): Inst
			return global(s, "global", nil)
		end,
	}
end

return { create = create }
