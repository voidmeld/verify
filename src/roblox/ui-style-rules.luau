--!strict

local Environment = require "./environment"
local Selector = require "./ui-style-selector"
local Values = require "./ui-values"

type Instance = Environment.Instance
export type Properties = { [Instance]: { [string]: unknown } }
export type Resolved = { sheet: Instance?, value: unknown, present: boolean, transition: unknown }
export type Matches = { [Instance]: { [Instance]: { [string]: boolean } } }
export type Host = {
	properties: Properties,
	transitions: Properties,
	derives: { [Instance]: { Instance } },
	scope: (Instance) -> Instance?,
	hasTag: (Instance, string) -> boolean,
	changed: (sheet: Instance) -> (),
}
export type Rules = {
	read resolve: (Instance, prop: string?, phantom: string?, memo: Matches?) -> Resolved,
	read forget: (sheet: Instance?) -> (),
	read dependsOn: (Instance, target: Instance, seen: { [Instance]: boolean }) -> boolean,
}
type Index = {
	rules: { Instance },
	byProperty: { [string]: { Instance } },
	candidates: { [string]: { Instance } },
	nested: { [Instance]: boolean },
	connections: { Environment.Connection },
}

local function unsupported(detail: string): never
	error("unsupported_ui_style: " .. detail, 0)
end

local function keyOf(property: string?, phantom: string?): string
	return if phantom == nil and property ~= nil then property else (property or "") .. "|" .. (phantom or "")
end

local function isStyleNode(env: Environment.Environment, object: Instance): boolean
	return env.isA(object, "StyleRule")
		or env.isA(object, "StyleSheet")
		or env.isA(object, "StyleLink")
		or env.isA(object, "StyleDerive")
end

local function token(sheet: Instance, value: unknown): unknown
	local seen: { [string]: boolean } = {}
	while type(value) == "string" and value:sub(1, 1) == "$" do
		local name = value:sub(2)
		if seen[name] then
			unsupported("cyclic token " .. name)
		end
		seen[name], value = true, sheet:GetAttribute(name)
		if value == nil then
			unsupported("missing token " .. name)
		end
	end
	return value
end

local function linkedSheet(env: Environment.Environment, object: Instance): Instance?
	local link = env.childWhichIsA(object, "StyleLink")
	if link == nil then
		return nil
	end
	for _, child in env.childrenOf(object) do
		if child ~= link and env.isA(child, "StyleLink") then
			unsupported "multiple StyleLinks"
		end
	end
	local linked = env.propertyOf(link, "StyleSheet")
	if linked == nil then
		return nil
	end
	local sheet = Environment.assertInstance(linked)
	assert(sheet:IsA "StyleSheet", "StyleLink requires a StyleSheet")
	return sheet
end

local function create(env: Environment.Environment, host: Host): Rules
	local properties, transitions = host.properties, host.transitions
	local parsed: { [string]: Selector.Selector }, indexes: { [Instance]: Index } = {}, {}

	local function forget(sheet: Instance?)
		if sheet == nil then
			for indexed in indexes do
				forget(indexed)
			end
			return
		end
		local index = indexes[sheet]
		if index then
			indexes[sheet] = nil
			for _, connection in index.connections do
				connection:Disconnect()
			end
		end
	end
	local function indexOf(sheet: Instance): Index
		local known = indexes[sheet]
		if known then
			return known
		end
		local index: Index = { rules = {}, byProperty = {}, candidates = {}, nested = {}, connections = {} }
		local function drop()
			host.changed(sheet)
		end
		local function watch<A...>(signal: Environment.Signal<A...>)
			table.insert(index.connections, env.connectFirst(signal, drop))
		end
		watch(sheet.ChildAdded)
		watch(sheet.ChildRemoved)
		for _, rule in sheet:GetChildren() do
			if not rule:IsA "StyleRule" then
				continue
			end
			table.insert(index.rules, rule)
			index.nested[rule] = #rule:GetChildren() > 0
			watch(rule:GetPropertyChangedSignal "Selector")
			watch(rule:GetPropertyChangedSignal "Priority")
			watch(rule.DescendantAdded)
			watch(rule.DescendantRemoving)
			local names: { [string]: boolean } = {}
			local function collect(values: { [string]: unknown }?)
				for name in pairs(values or {}) do
					names[name] = true
				end
			end
			collect(properties[rule])
			collect(transitions[rule])
			names["*"] = nil
			for _, descendant in rule:GetDescendants() do
				if descendant:IsA "StyleRule" then
					collect(properties[descendant])
				end
			end
			for name in names do
				local list = index.byProperty[name] or {}
				index.byProperty[name] = list
				table.insert(list, rule)
			end
		end
		indexes[sheet] = index
		return index
	end
	local function candidatesFor(index: Index, prop: string): { Instance }
		local known = index.candidates[prop]
		if known then
			return known
		end
		local found = table.clone(index.byProperty[prop] or {})
		for _, rule in index.rules do
			local own = transitions[rule]
			if own ~= nil and own["*"] ~= nil and table.find(found, rule) == nil then
				table.insert(found, rule)
			end
		end
		index.candidates[prop] = found
		return found
	end
	local function matches(rule: Instance, object: Instance, phantom: string?): boolean
		local source = Values.string(env.propertyOf(rule, "Selector"))
		local selector = parsed[source] or Selector.parse(source)
		parsed[source] = selector
		local found = false
		for _, branch in selector do
			if branch.phantom == phantom and Selector.matches(branch, object, host.hasTag, env) then
				found = true
			end
		end
		return found
	end
	local function remembered(memo: Matches?, rule: Instance, object: Instance, phantom: string?): boolean
		if memo == nil then
			return matches(rule, object, phantom)
		end
		local byRule = memo[object] or {}
		memo[object] = byRule
		local byPhantom = byRule[rule] or {}
		byRule[rule] = byPhantom
		local key = phantom or ""
		if byPhantom[key] == nil then
			byPhantom[key] = matches(rule, object, phantom)
		end
		return byPhantom[key]
	end

	local function resolve(object: Instance, prop: string?, phantom: string?, memo: Matches?): Resolved
		local sheet = host.scope(object)
		local result: Resolved = {
			sheet = sheet,
			value = if phantom or prop == nil then nil else env.defaultPropertyOf(object, prop),
			present = false,
			transition = nil,
		}
		if sheet == nil then
			return result
		end
		if #(host.derives[sheet] or {}) > 0 then
			unsupported "StyleSheet derives"
		end
		local valuePriority: number?, transitionPriority: number? = nil, nil
		local index = indexOf(sheet)
		for _, rule in if prop then candidatesFor(index, prop) else index.rules do
			if
				prop == nil
				and phantom
				and not Values.string(env.propertyOf(rule, "Selector")):find("::" .. phantom, 1, true)
			then
				continue
			end
			if index.nested[rule] then
				unsupported "nested StyleRules"
			end
			if not remembered(memo, rule, object, phantom) then
				continue
			end
			result.present = true
			if prop == nil then
				continue
			end
			local priority = Values.number(env.propertyOf(rule, "Priority"))
			local own, values = transitions[rule], properties[rule]
			local transition = if own then own[prop] or own["*"] else nil
			if transition ~= nil then
				if priority == transitionPriority then
					unsupported("equal-priority transition " .. prop)
				elseif transitionPriority == nil or priority > transitionPriority then
					transitionPriority, result.transition = priority, transition
				end
			end
			local value = if values then values[prop] else nil
			if value ~= nil then
				if priority == valuePriority then
					unsupported("equal-priority property " .. prop)
				elseif valuePriority == nil or priority > valuePriority then
					valuePriority, result.value = priority, token(sheet, value)
				end
			end
		end
		result.transition = token(sheet, result.transition)
		return result
	end

	local function dependsOn(sheet: Instance, target: Instance, seen: { [Instance]: boolean }): boolean
		if sheet == target or seen[sheet] then
			return sheet == target
		end
		seen[sheet] = true
		for _, base in host.derives[sheet] or {} do
			if dependsOn(base, target, seen) then
				return true
			end
		end
		for _, child in env.childrenOf(sheet) do
			local base = if env.isA(child, "StyleDerive") then env.propertyOf(child, "StyleSheet") else nil
			if Environment.isInstance(base) and dependsOn(Environment.assertInstance(base), target, seen) then
				return true
			end
		end
		return false
	end

	return { resolve = resolve, forget = forget, dependsOn = dependsOn }
end

return {
	create = create,
	linkedSheet = linkedSheet,
	unsupported = unsupported,
	keyOf = keyOf,
	isStyleNode = isStyleNode,
}
