--!strict

local Nodes = require "./environment-nodes"
local createChanges = require "./environment-changes"
local createHooks = require "./environment-hooks"
local Types = require "./environment-types"

type Instance = Types.Instance
type State = Types.State

local describe, isObject, forgetNames = Nodes.describe, Nodes.isObject, Types.forgetNames

local function disconnectAll(state: State)
	if state.signals ~= nil then
		for _, signal in state.signals do
			signal:DisconnectAll()
		end
	end
end

local function create(
	settings: Types.Options,
	nodes: Nodes.Nodes,
	hooks: createHooks.Hooks,
	changes: createChanges.Changes
)
	local stateOf, fireSignal = nodes.stateOf, nodes.fireSignal
	local armed, inject = hooks.armed, hooks.inject
	local touch, stampUp, stampDown, changed = changes.touch, changes.stampUp, changes.stampDown, changes.changed
	local alive, ancestryOrder = 0, 0

	local function collect(object: Instance, childrenFirst: boolean): { Instance }
		local objects: { Instance } = {}
		local function visit(current: Instance)
			if not childrenFirst then
				table.insert(objects, current)
			end
			local kids = stateOf(current).children
			if kids ~= nil then
				for _, child in kids do
					visit(child)
				end
			end
			if childrenFirst then
				table.insert(objects, current)
			end
		end
		visit(object)
		return objects
	end

	local function ancestors(parent: Instance?): { Instance }
		local objects: { Instance } = {}
		local walk = parent
		while walk ~= nil do
			table.insert(objects, walk)
			walk = stateOf(walk).parent
		end
		return objects
	end

	local function move(object: Instance, state: State, parent: Instance?)
		local previous = state.parent
		if previous == parent then
			return
		end
		local hasKids = state.children ~= nil and #state.children > 0
		local objects: { Instance } = if hasKids then collect(object, false) else { object }
		local leaving: { Instance } = if previous ~= nil then ancestors(previous) else {}
		local joining: { Instance } = if parent ~= nil then ancestors(parent) else {}
		while #leaving > 0 and #joining > 0 and leaving[#leaving] == joining[#joining] do
			table.remove(leaving)
			table.remove(joining)
		end
		if #leaving > 0 then
			for _, descendant in objects do
				stateOf(descendant).removing = true
			end
			for _, descendant in objects do
				for _, ancestor in leaving do
					fireSignal(stateOf(ancestor), "DescendantRemoving", descendant)
				end
			end
		end
		if previous ~= nil then
			local previousState = stateOf(previous)
			local siblings = previousState.children
			if siblings ~= nil then
				local index = table.find(siblings, object)
				if index ~= nil then
					table.remove(siblings, index)
					forgetNames(previousState)
				end
			end
		end
		state.parent = parent
		if parent ~= nil then
			local parentState = stateOf(parent)
			local kids: { Instance } = parentState.children or {}
			parentState.children = kids
			table.insert(kids, object)
			forgetNames(parentState)
		end
		for _, descendant in objects do
			local descendantState = stateOf(descendant)
			descendantState.removing = false
			if previous ~= nil and descendant == object then
				local oldOrder = descendantState.parentOrder
				if oldOrder ~= nil and table.find(leaving, previous) == nil then
					local orders: { [Instance]: number } = descendantState.ancestryOrders or {}
					descendantState.ancestryOrders = orders
					orders[previous] = oldOrder
				end
				descendantState.parentOrder = nil
			end
			if descendantState.ancestryOrders ~= nil then
				for _, ancestor in leaving do
					descendantState.ancestryOrders[ancestor] = nil
				end
			end
			if #joining > 0 then
				ancestryOrder += 1
				if #joining == 1 and descendant == object and joining[1] == parent then
					descendantState.parentOrder = ancestryOrder
				else
					local orders: { [Instance]: number } = descendantState.ancestryOrders or {}
					descendantState.ancestryOrders = orders
					for _, ancestor in joining do
						orders[ancestor] = ancestryOrder
					end
				end
			end
		end
		stampUp(previous)
		stampDown(object)
		if #hooks.mutations > 0 then
			hooks.mutated(object, "parent", "Parent")
		end
		if previous ~= nil then
			fireSignal(stateOf(previous), "ChildRemoved", object)
		end
		for _, descendant in objects do
			for _, ancestor in joining do
				fireSignal(stateOf(ancestor), "DescendantAdded", descendant)
			end
		end
		if parent ~= nil then
			fireSignal(stateOf(parent), "ChildAdded", object)
		end
		if hasKids then
			for _, descendant in collect(object, true) do
				fireSignal(stateOf(descendant), "AncestryChanged", object, parent)
			end
		else
			fireSignal(state, "AncestryChanged", object, parent)
		end
		changed(object, state, "Parent")
	end

	local function setParent(object: Instance, state: State, parent: Instance?)
		touch()
		if armed.setParent then
			inject("setParent", state, nil, object, nil, parent)
		end
		if state.destroyed or state.destroying or state.removing then
			error(("The Parent property of %s is locked"):format(describe(state)), 4)
		end
		if parent ~= nil and (not isObject(parent) or not stateOf(parent).class.instance) then
			error(("Parent of %s must be an Instance of this environment"):format(describe(state)), 4)
		end
		local walk = parent
		while walk ~= nil do
			if walk == object then
				error(("Attempt to set %s as its own ancestor"):format(describe(state)), 4)
			end
			walk = stateOf(walk).parent
		end
		if
			settings.validateProperty ~= nil
			and settings.validateProperty(state.className, "Parent", parent, "set") == false
		then
			return
		end
		move(object, state, parent)
	end

	local function retire(state: State)
		state.destroyed = true
		alive -= 1
	end

	local function destroy(object: Instance, state: State)
		if state.destroyed or state.destroying then
			return
		end
		touch()
		if state.removing then
			error(("The Parent property of %s is locked"):format(describe(state)), 4)
		end
		if armed.destroy then
			inject("destroy", state, nil, object, nil, nil)
		end
		state.destroying = true
		local inputActions = changes.inputActions()
		if inputActions then
			inputActions.destroying(object)
		end
		fireSignal(state, "Destroying")
		hooks.mutated(object, "destroy", "")
		move(object, state, nil)
		if state.children ~= nil then
			for _, child in table.clone(state.children) do
				destroy(child, stateOf(child))
			end
		end
		retire(state)
		if inputActions then
			inputActions.released(object)
		end
		disconnectAll(state)
	end

	local function release(object: Types.Object)
		local state = stateOf(object)
		if state.class.instance then
			destroy(state.object, state)
		elseif not state.destroyed then
			retire(state)
			disconnectAll(state)
			if state.doubles ~= nil then
				table.clear(state.doubles)
			end
		end
	end

	local function descendantOrderOf(ancestor: Instance, object: Instance): number?
		local state = stateOf(object)
		if state.parent == ancestor and state.parentOrder ~= nil then
			return state.parentOrder
		end
		local orders = state.ancestryOrders
		return if orders ~= nil then orders[ancestor] else nil
	end

	return {
		move = move,
		setParent = setParent,
		destroy = destroy,
		release = release,
		descendantOrderOf = descendantOrderOf,
		born = function()
			alive += 1
		end,
		liveObjects = function(): number
			return alive
		end,
	}
end

export type Tree = typeof(create(error "", error "", error "", error ""))

return create
