--!strict

local Model = require "./environment-model"
local Nodes = require "./environment-nodes"
local Types = require "./environment-types"
local Vm = require "./value"

type Instance = Types.Instance
type Object = Types.Object
type State = Types.State

local function setDouble(state: State, name: string, entry: Types.Override?)
	local doubles: { [string]: Types.Override } = state.doubles or {}
	state.doubles = doubles
	doubles[name] = entry
end

local function create(model: Model.Model, nodes: Nodes.Nodes, fakes: { [string]: unknown })
	local specs, stateOf = model.specs, nodes.stateOf

	local function fakeFor(className: string, member: string): unknown
		local walk: string? = className
		while walk ~= nil do
			local found = fakes[walk .. "." .. member]
			if found ~= nil then
				return found
			end
			walk = specs[walk].super
		end
		return nil
	end

	local function classFake(state: State, member: string): boolean
		return type(state.class.methods[member]) == "function" or fakeFor(state.className, member) ~= nil
	end

	local function hasFake(object: Instance, member: string): boolean
		local state = stateOf(object)
		return (state.doubles ~= nil and state.doubles[member] ~= nil and state.doubles[member].handler ~= nil)
			or (state.defaults ~= nil and state.defaults[member] ~= nil)
			or classFake(state, member)
	end
	local function memberMethod(object: Instance, state: State, key: string): Types.InstanceMethod?
		local method = state.class.methods[key]
		if method == nil then
			return nil
		end
		local found = if method == true then fakeFor(state.className, key) else method
		if found == nil then
			return function(_self: Object, ...: unknown): ...unknown
				local override = if state.doubles ~= nil then state.doubles[key] else nil
				local handler = if override then Vm.value(override.handler) else nil
				if type(handler) == "function" then
					return handler(object, ...)
				end
				local default = if state.defaults then state.defaults[key] else nil
				if default then
					return default(object, ...)
				end
				if hasFake(object, key) then
					return assert(memberMethod(object, state, key))(object, ...)
				end
				error(
					("unsupported_method: %s.%s is declared but has no simulation or configured fake"):format(
						state.className,
						key
					),
					2
				)
			end
		end
		local implementation = Vm.value(found)
		assert(type(implementation) == "function", "simulated method must be a function")
		return function(_self: Object, ...: unknown): ...unknown
			return implementation(object, ...)
		end
	end

	local function scopeMethods(classes: { [string]: { [string]: unknown } })
		type Methods = { [string]: Types.InstanceMethod }
		local shared: { [string]: Methods } = {}
		local installed: { [State]: Methods } = setmetatable({}, { __mode = "ks" })
		local function install(object: Object)
			local name = object.ClassName
			local declared = classes[name]
			if declared == nil then
				return
			end
			local state = stateOf(object)
			local methods = shared[name]
			if methods == nil then
				methods = {}
				shared[name] = methods
				for member, method in declared do
					if not classFake(state, member) then
						assert(
							state.class.properties[member] == nil
								and not state.class.events[member]
								and member ~= "ClassName"
								and member ~= "Parent",
							"a property or event cannot be a method double"
						)
						local handler = Vm.value(method)
						assert(type(handler) == "function", "method override must be a function")
						methods[member] = handler
					end
				end
			end
			local previous = state.defaults
			local added = methods
			if
				previous
				or (state.doubles ~= nil and next(state.doubles) ~= nil)
				or (state.extras ~= nil and next(state.extras) ~= nil)
			then
				added = {}
				for member, method in methods do
					if not (previous and previous[member]) and not (state.doubles ~= nil and state.doubles[member]) then
						assert(
							not (state.extras ~= nil and state.extras[member]),
							"a property cannot be a method double"
						)
						added[member] = method
					end
				end
			end
			if next(added) == nil then
				return
			end
			local combined: Methods = if previous then table.clone(previous) else added
			for member, method in added do
				combined[member] = method
			end
			state.defaults = combined
			installed[state] = added
			if state.bound then
				for member in added do
					state.bound[member] = nil
				end
			end
		end
		local function close()
			for state, added in installed do
				local current = state.defaults
				local kept = if current and current ~= added then table.clone(current) else nil
				for member in added do
					if kept then
						kept[member] = nil
					end
					if state.bound then
						state.bound[member] = nil
					end
				end
				state.defaults = kept
			end
			table.clear(installed)
		end
		return install, close
	end
	local function fakeOn<O, A..., R...>(object: O, name: string, handler: (O, A...) -> R...)
		local state = stateOf(object)
		if
			state.class.properties[name] ~= nil
			or state.class.events[name] == true
			or name == "ClassName"
			or name == "Parent"
			or (state.extras ~= nil and state.extras[name])
		then
			error(
				("%s of %s is a property or event and cannot be a method double"):format(name, Nodes.describe(state)),
				2
			)
		end
		local doubles: { [string]: Types.Override } = state.doubles or {}
		state.doubles = doubles
		local entry: Types.Override = { handler = Vm.value(handler), previous = doubles[name], active = true }
		doubles[name] = entry
		return function()
			if not entry.active then
				return
			end
			entry.active = false
			entry.handler = nil
			entry.bound = nil
			if doubles[name] == entry then
				local previous = entry.previous
				while previous ~= nil and not previous.active do
					previous = previous.previous
				end
				doubles[name] = previous
				entry.previous = nil
			end
		end
	end
	return {
		memberMethod = memberMethod,
		hasFake = hasFake,
		scopeMethods = scopeMethods,
		fakeOn = fakeOn,
		set = setDouble,
	}
end

export type Doubles = typeof(create(error "", error "", error ""))

return create
