--!strict

local Model = require "./environment-model"
local Nodes = require "./environment-nodes"
local createChanges = require "./environment-changes"
local createHooks = require "./environment-hooks"
local Types = require "./environment-types"
local Shape = require "../core/shape"

type Instance = Types.Instance
type Object = Types.Object
type Snapshot = Types.Snapshot
type State = Types.State

local readProp, writeProp = Types.readProp, Types.writeProp

local function attributesOf(state: State): { [string]: unknown }
	return if state.attributes ~= nil then table.clone(state.attributes) else {}
end

local function create(
	model: Model.Model,
	nodes: Nodes.Nodes,
	hooks: createHooks.Hooks,
	changes: createChanges.Changes,
	newObject: (className: string) -> Instance
)
	local stateOf, stampDown = nodes.stateOf, changes.stampDown
	local hidden: { [string]: Types.Hidden } = {}

	local function snapshot(object: Instance): Snapshot
		local function walk(current: Instance): Snapshot
			local state = stateOf(current)
			local properties: { [string]: unknown } = {}
			for key in state.classDefaults do
				if key ~= "Name" then
					local value = readProp(state, key)
					if value ~= nil then
						properties[key] = value
					end
				end
			end
			if state.values ~= nil then
				for key, raw in state.values do
					if key ~= "Name" and raw ~= Types.NIL_OVERRIDE then
						properties[key] = raw
					end
				end
			end
			local children: { Snapshot } = {}
			if state.children ~= nil then
				for _, child in state.children do
					table.insert(children, walk(child))
				end
			end
			return {
				className = state.className,
				name = readProp(state, "Name"),
				properties = properties,
				attributes = attributesOf(state),
				children = children,
			}
		end
		return walk(object)
	end
	local function concealedBy(object: Instance): { [string]: Types.Restore }
		local concealed: { [string]: Types.Restore } = {}
		for name, read in hidden do
			local restore = read(object)
			if restore then
				concealed[name] = restore
			end
		end
		return concealed
	end

	local function factsOf(object: Instance): Types.Facts
		local state = stateOf(object)
		local properties: { [string]: unknown } = {}
		if state.values ~= nil then
			for key, raw in state.values do
				local value = if raw == Types.NIL_OVERRIDE then nil else raw
				if value ~= model.defaultValueOf(state.className, state.class, key) then
					properties[key] = value
				end
			end
		end
		return {
			className = state.className,
			properties = properties,
			attributes = attributesOf(state),
			tags = Nodes.tagsOf(state),
			hidden = concealedBy(object),
			worldPivotSet = state.worldPivotSet,
		}
	end

	local function adopt(facts: Types.Facts): Instance
		local object = newObject(facts.className)
		local state = stateOf(object)
		for key, value in facts.properties do
			writeProp(state, key, value)
			if state.class.properties[key] == nil then
				Nodes.declareExtra(state, key)
			end
		end
		if next(facts.attributes) ~= nil then
			state.attributes = table.clone(facts.attributes)
		end
		if #facts.tags > 0 then
			state.tags = Shape.setOf(facts.tags)
		end
		state.worldPivotSet = facts.worldPivotSet
		return object
	end

	return {
		childrenOf = function(object: Instance): { Instance }
			local kids = stateOf(object).children
			return if kids ~= nil then table.clone(kids) else {}
		end,
		parentOf = function(object: Instance): Instance?
			return stateOf(object).parent
		end,
		isA = function(object: Object, className: string): boolean
			return model.isA(stateOf(object).className, className)
		end,
		nameOf = function(object: Instance): string
			return Nodes.nameOf(stateOf(object))
		end,
		hasTag = function(object: Instance, tag: string): boolean
			local tags = stateOf(object).tags
			return tags ~= nil and tags[tag] == true
		end,
		childWhichIsA = function(object: Instance, className: string): Instance?
			local kids = stateOf(object).children
			if kids ~= nil then
				for _, child in kids do
					if model.isA(stateOf(child).className, className) then
						return child
					end
				end
			end
			return nil
		end,
		isPropertyModified = function(object: Instance, property: string): boolean
			local state = stateOf(object)
			if state.class.properties[property] == nil then
				Nodes.memberError(state, property)
			end
			if state.values == nil or state.values[property] == nil then
				return false
			end
			return readProp(state, property) ~= model.defaultValueOf(state.className, state.class, property)
		end,
		authoredOf = function(object: Instance, property: string): (unknown, boolean)
			local state = stateOf(object)
			if state.class.properties[property] == nil then
				Nodes.memberError(state, property)
			end
			local values = state.values
			if
				values == nil
				or values[property] == nil
				or readProp(state, property) == model.defaultValueOf(state.className, state.class, property)
			then
				return readProp(state, property), false
			end
			return Nodes.valueOf(state, property), true
		end,
		storedOf = function(object: Object, key: string): unknown
			return readProp(stateOf(object), key)
		end,
		propertyOf = function(object: Object, key: string): unknown
			local state = stateOf(object)
			if state.class.access[key] ~= "callback" then
				return Nodes.valueOf(state, key)
			end
			local double = if state.doubles ~= nil then state.doubles[key] else nil
			return if double then double.handler else nil
		end,
		callbackContext = function(object: Object, key: string): unknown
			local doubles = stateOf(object).doubles
			local entry = if doubles ~= nil then doubles[key] else nil
			return if entry then entry.context else nil
		end,
		defaultPropertyOf = function(object: Instance, key: string): unknown
			local state = stateOf(object)
			if state.class.properties[key] == nil then
				Nodes.memberError(state, key)
			end
			return model.defaultOf(state.className, state.class, key)
		end,
		defaultClassProperty = function(className: string, key: string): unknown
			local class = model.resolve(className)
			assert(class ~= nil and class.properties[key] ~= nil, "unknown class property: " .. className .. "." .. key)
			return model.defaultOf(className, class, key)
		end,
		tagsOf = function(object: Instance): { string }
			return Nodes.tagsOf(stateOf(object))
		end,
		attributeOf = function(object: Instance, name: string): unknown
			local attrs = stateOf(object).attributes
			return if attrs ~= nil then attrs[name] else nil
		end,
		isAlive = function(object: Object): boolean
			return not stateOf(object).destroyed
		end,
		snapshot = snapshot,
		factsOf = factsOf,
		adopt = adopt,
		hide = function(name: string, read: Types.Hidden)
			hidden[name] = read
		end,
		hiddenChanged = function(object: Instance, name: string)
			hooks.mutated(object, "hidden", name)
		end,
		hiddenOf = function(object: Instance, name: string): Types.Restore?
			return assert(hidden[name], "unknown hidden state: " .. name)(object)
		end,
		replaceAttributes = function(object: Instance, attributes: { [string]: unknown })
			stateOf(object).attributes = if next(attributes) ~= nil then table.clone(attributes) else nil
			stampDown(object)
		end,
	}
end

return create
