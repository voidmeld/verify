--!strict

local Types = require "./environment-types"

type Instance = Types.Instance
type Map = (Instance) -> Instance?
type Store<T> = { [Instance]: T }
type Changed = (Instance) -> ()

local function same(object: Instance): Instance?
	return object
end

local function registry<T>(name: string, copy: (T, Map) -> T): (Types.Environment, Changed?) -> Store<T>
	local stores: { [Types.Environment]: Store<T> } = {}
	setmetatable(stores, { __mode = "kvs" })
	local listeners: { [Types.Environment]: Changed } = {}
	setmetatable(listeners, { __mode = "kvs" })
	return function(environment: Types.Environment, changed: Changed?): Store<T>
		local store: Store<T> = {}
		setmetatable(store, { __mode = "ks" })
		stores[environment] = store
		if changed then
			listeners[environment] = changed
		end
		environment.hide(name, function(object: Instance): Types.Restore?
			local value = store[object]
			if value == nil then
				return nil
			end
			local kept = copy(value, same)
			return function(target: Types.Environment, counterpart: Instance, map: Map)
				local other = stores[target]
				if other == nil then
					return
				end
				other[counterpart] = copy(kept, map)
				local listener = listeners[target]
				if listener then
					listener(counterpart)
				end
			end
		end)
		return store
	end
end

return { registry = registry }
