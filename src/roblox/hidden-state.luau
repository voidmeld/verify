--!strict
local Types = require "./environment-types"
type Inst = Types.Instance
type Map = (Inst) -> Inst?
type Store<T> = { [Inst]: T }
type Changed = (Inst) -> ()
type Held<T> = { values: Store<T>, changed: Changed? }

local WEAK_KVS, WEAK_KS = { __mode = "kvs" }, { __mode = "ks" }
local function same(obj: Inst): Inst?
	return obj
end

local function registry<T>(name: string, copy: (T, Map) -> T): (Types.Environment, Changed?) -> Store<T>
	local stores: { [Types.Environment]: Held<T> } = setmetatable({}, WEAK_KVS)
	return function(env: Types.Environment, changed: Changed?): Store<T>
		local store: Store<T> = setmetatable({}, WEAK_KS)
		local held: Held<T> = { values = store, changed = changed }
		stores[env] = held
		env.hide(name, function(obj: Inst): Types.Restore?
			local value = held.values[obj]
			if value == nil then
				return nil
			end
			local kept = copy(value, same)
			return function(target: Types.Environment, counterpart: Inst, map: Map)
				local other = stores[target]
				if other ~= nil then
					other.values[counterpart] = copy(kept, map)
					if other.changed then
						other.changed(counterpart)
					end
				end
			end
		end)
		return store
	end
end

return { registry = registry }
