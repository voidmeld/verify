--!strict

local Types = require "./environment-types"

type Instance = Types.Instance
type Map = (Instance) -> Instance?
type Store<T> = { [Instance]: T }
type Changed = (Instance) -> ()
type Held<T> = { values: Store<T>, changed: Changed? }

local function same(object: Instance): Instance?
	return object
end

local function registry<T>(name: string, copy: (T, Map) -> T): (Types.Environment, Changed?) -> Store<T>
	local stores: { [Types.Environment]: Held<T> } = {}
	setmetatable(stores, { __mode = "kvs" })
	return function(environment: Types.Environment, changed: Changed?): Store<T>
		local store: Store<T> = {}
		setmetatable(store, { __mode = "ks" })
		local held: Held<T> = { values = store, changed = changed }
		stores[environment] = held
		environment.hide(name, function(object: Instance): Types.Restore?
			local value = held.values[object]
			if value == nil then
				return nil
			end
			local kept = copy(value, same)
			return function(target: Types.Environment, counterpart: Instance, map: Map)
				local other = stores[target]
				if other == nil then
					return
				end
				other.values[counterpart] = copy(kept, map)
				if other.changed then
					other.changed(counterpart)
				end
			end
		end)
		return store
	end
end

return { registry = registry }
