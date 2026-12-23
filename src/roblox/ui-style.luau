--!strict

local Environment = require "./environment"
local Selector = require "./ui-style-selector"
local Values = require "./ui-values"
local Transition = require "./ui-style-transition"

type Instance = Environment.Instance
export type Properties = { [Instance]: { [string]: unknown } }
export type Controller = {
	styled: (Instance, string, string?) -> unknown,
	component: (Instance, string, string) -> unknown,
	signal: (Instance, string) -> Environment.Signal<()>,
	step: () -> (),
	cached: (() -> ()) -> (),
	close: () -> (),
	invalidate: (Instance?) -> (),
	animating: (boolean?) -> boolean,
}
type Scope = { sheet: Instance?, root: Instance? }
type Resolved = { sheet: Instance?, value: unknown, present: boolean, transition: unknown }
type Watch = { signal: Environment.Signal<()>, sheet: Instance?, value: unknown }
type Animated = { property: string, phantom: string?, motion: Transition.Motion, dirty: number? }
type Index = {
	rules: { Instance },
	byProperty: { [string]: { Instance } },
	candidates: { [string]: { Instance } },
	nested: { [Instance]: boolean },
	connections: { Environment.Connection },
}

local PHANTOMS = { UIPadding = true, UICorner = true, UIStroke = true, UIGradient = true }
local STYLE_MEMBERS: { [string]: boolean } = { Name = true, GuiState = true, Interactable = true }
local WATCHED_MEMBERS = { "Name", "GuiState", "Interactable", "Parent", "Selector", "Priority", "StyleSheet" }
local WEAK_KEYS = { __mode = "ks" }

local function unsupported(detail: string): never
	error("unsupported_ui_style: " .. detail, 0)
end

local function create(
	env: Environment.Environment,
	properties: Properties,
	transitions: Properties,
	derives: { [Instance]: { Instance } }
): Controller
	local animated: { [Instance]: { [string]: Animated } } = {}
	local timed: { [Animated]: Instance } = {}
	local transitioned: { [Animated]: Instance } = {}
	local stale: { [Animated]: Instance } = {}
	local dirtyReads: { [Instance]: boolean } = {}
	local dirtyWatches: { [Instance]: boolean } = {}
	local keptValues: { [Instance]: { [string]: Resolved } } = {}
	local keptScopes: { [Instance]: Scope } = {}
	local dirtyScopes: { [Instance]: boolean } = {}
	local watches: { [Instance]: { [string]: Watch } } = {}
	local reads: { [Instance]: { [string]: { sheet: Instance?, value: unknown } } } = {}
	local scopeRoots: { [Instance]: Instance } = {}
	setmetatable(animated, WEAK_KEYS)
	setmetatable(timed, WEAK_KEYS)
	setmetatable(transitioned, WEAK_KEYS)
	setmetatable(stale, WEAK_KEYS)
	setmetatable(dirtyReads, WEAK_KEYS)
	setmetatable(dirtyWatches, WEAK_KEYS)
	setmetatable(keptValues, WEAK_KEYS)
	setmetatable(keptScopes, WEAK_KEYS)
	setmetatable(dirtyScopes, WEAK_KEYS)
	setmetatable(watches, WEAK_KEYS)
	setmetatable(reads, WEAK_KEYS)
	setmetatable(scopeRoots, WEAK_KEYS)

	local refresh: (boolean?) -> () = function() end
	local observe: () -> () = function() end
	local observed: Environment.Connection?, tags: Environment.Connection?, writes: Environment.Connection? =
		nil, nil, nil
	local previousTag: { object: Instance, tag: string, present: boolean }? = nil
	local pendingAt: number?, staleSince: number? = nil, nil
	local parsed: { [string]: Selector.Selector }, indexes: { [Instance]: Index } = {}, {}
	local frameScopes: { [Instance]: Scope }? = nil
	local frameValues: { [Instance]: { [string]: Resolved } }? = nil
	local frameStyled: { [Instance]: { [string]: { value: unknown } } }? = nil
	local frameMatches: { [Instance]: { [Instance]: { [string]: boolean } } }? = nil

	local function isStyleNode(obj: Instance): boolean
		return env.isA(obj, "StyleRule")
			or env.isA(obj, "StyleSheet")
			or env.isA(obj, "StyleLink")
			or env.isA(obj, "StyleDerive")
	end
	local function hasTag(obj: Instance, tag: string): boolean
		local p = previousTag
		return if p and p.object == obj and p.tag == tag then p.present else env.hasTag(obj, tag)
	end
	local function mark(subtree: Instance?, within: ((Instance) -> boolean)?, keepAnim: boolean?)
		local now = env.now()
		staleSince = if keepAnim then staleSince else staleSince or now
		if subtree == nil then
			table.clear(keptValues)
			table.clear(keptScopes)
			for obj in reads do
				dirtyReads[obj] = true
			end
			for obj in watches do
				dirtyWatches[obj] = true
			end
			for entry, obj in pairs(transitioned) do
				entry.dirty = entry.dirty or now
				stale[entry] = obj
			end
			return
		end
		local pending = { subtree }
		while #pending > 0 do
			local obj = assert(table.remove(pending))
			if within then
				if not within(obj) then
					continue
				end
				env.stampLayout(obj)
			end
			dirtyReads[obj], dirtyWatches[obj], keptValues[obj], keptScopes[obj] = true, true, nil, nil
			local entries = if keepAnim then nil else animated[obj]
			if entries then
				for _, entry in entries do
					if transitioned[entry] then
						entry.dirty, stale[entry] = entry.dirty or now, obj
					end
				end
			end
			for _, child in env.childrenOf(obj) do
				table.insert(pending, child)
			end
		end
	end
	local function dirty(subtree: Instance?, within: ((Instance) -> boolean)?)
		pendingAt = nil
		mark(subtree, within)
	end
	local function forget(sheet: Instance)
		local idx = indexes[sheet]
		if idx then
			indexes[sheet] = nil
			for _, conn in idx.connections do
				conn:Disconnect()
			end
		end
	end
	local function ownSheet(obj: Instance): Instance?
		local link = env.childWhichIsA(obj, "StyleLink")
		if link then
			for _, child in env.childrenOf(obj) do
				if child ~= link and env.isA(child, "StyleLink") then
					unsupported "multiple StyleLinks"
				end
			end
			local sheet = env.propertyOf(link, "StyleSheet")
			if sheet ~= nil then
				local inst = Environment.assertInstance(sheet)
				assert(inst:IsA "StyleSheet", "StyleLink requires a StyleSheet")
				scopeRoots[obj] = inst
				return inst
			end
		end
		return nil
	end
	local function dependsOn(sheet: Instance, target: Instance, seen: { [Instance]: boolean }): boolean
		if sheet == target or seen[sheet] then
			return sheet == target
		end
		seen[sheet] = true
		for _, base in derives[sheet] or {} do
			if dependsOn(base, target, seen) then
				return true
			end
		end
		for _, child in env.childrenOf(sheet) do
			if env.isA(child, "StyleDerive") then
				local base = env.propertyOf(child, "StyleSheet")
				if Environment.isInstance(base) and dependsOn(Environment.assertInstance(base), target, seen) then
					return true
				end
			end
		end
		return false
	end
	local function invalidate(obj: Instance?)
		if obj == nil then
			env.invalidateLayout()
			for sheet in indexes do
				forget(sheet)
			end
			refresh(true)
			dirty()
			return
		end
		if env.isA(obj, "StyleLink") then
			local parent = env.parentOf(obj)
			if parent then
				scopeRoots[parent] = nil
				refresh(true)
				dirty(parent)
				env.invalidateLayout(parent)
			end
			return
		end
		local cur: Instance? = obj
		while cur and not env.isA(cur, "StyleSheet") do
			cur = env.parentOf(cur)
		end
		if cur == nil then
			return
		end
		local sheet = cur
		forget(sheet)
		for root, linked in scopeRoots do
			if not env.isAlive(root) then
				scopeRoots[root] = nil
			elseif dependsOn(linked, sheet, {}) then
				refresh(true)
				if not dirtyScopes[root] then
					dirty(root, function(d: Instance): boolean
						local nested = scopeRoots[d]
						return nested == nil or dependsOn(nested, sheet, {})
					end)
					dirtyScopes[root] = true
				end
			end
		end
	end
	local function scope(obj: Instance): Instance?
		local scopes = if observed ~= nil then keptScopes else frameScopes
		local walked: { Instance }, found: Instance?, root: Instance?, cur: Instance? = {}, nil, nil, obj
		while cur do
			local known = if scopes then scopes[cur] else nil
			if known then
				found, root = known.sheet, known.root
				break
			end
			table.insert(walked, cur)
			found = ownSheet(cur)
			if found then
				root = cur
				break
			end
			cur = env.parentOf(cur)
		end
		if scopes then
			for _, visited in walked do
				scopes[visited] = { sheet = found, root = root }
			end
		end
		if root then
			dirtyScopes[root] = nil
		end
		return found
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
	local function indexOf(sheet: Instance): Index
		local known = indexes[sheet]
		if known then
			return known
		end
		local idx: Index = { rules = {}, byProperty = {}, candidates = {}, nested = {}, connections = {} }
		local function drop()
			invalidate(sheet)
		end
		local function watchSig<A...>(sig: Environment.Signal<A...>)
			table.insert(idx.connections, env.connectFirst(sig, drop))
		end
		watchSig(sheet.ChildAdded)
		watchSig(sheet.ChildRemoved)
		for _, rule in sheet:GetChildren() do
			if not rule:IsA "StyleRule" then
				continue
			end
			table.insert(idx.rules, rule)
			idx.nested[rule] = #rule:GetChildren() > 0
			watchSig(rule:GetPropertyChangedSignal "Selector")
			watchSig(rule:GetPropertyChangedSignal "Priority")
			watchSig(rule.DescendantAdded)
			watchSig(rule.DescendantRemoving)
			local names: { [string]: boolean } = {}
			for name in pairs(properties[rule] or {}) do
				names[name] = true
			end
			for name in pairs(transitions[rule] or {}) do
				if name ~= "*" then
					names[name] = true
				end
			end
			for _, desc in rule:GetDescendants() do
				if desc:IsA "StyleRule" then
					for name in pairs(properties[desc] or {}) do
						names[name] = true
					end
				end
			end
			for name in names do
				local list = idx.byProperty[name] or {}
				idx.byProperty[name] = list
				table.insert(list, rule)
			end
		end
		indexes[sheet] = idx
		return idx
	end

	local function resolveFresh(obj: Instance, prop: string?, phantom: string?): (Instance?, unknown, boolean, unknown)
		local sheet = scope(obj)
		local result: unknown = if phantom or prop == nil then nil else env.defaultPropertyOf(obj, prop)
		if sheet == nil then
			return nil, result, false, nil
		end
		if #(derives[sheet] or {}) > 0 then
			unsupported "StyleSheet derives"
		end
		local winPrio: number?, trPrio: number?, trVal: unknown, present = nil, nil, nil, false
		local idx = indexOf(sheet)
		local candidates: { Instance } = idx.rules
		if prop then
			local known = idx.candidates[prop]
			if known == nil then
				known = table.clone(idx.byProperty[prop] or {})
				local seen: { [Instance]: boolean } = {}
				for _, r in known do
					seen[r] = true
				end
				for _, r in idx.rules do
					local ct = transitions[r]
					if ct ~= nil and ct["*"] ~= nil and not seen[r] then
						table.insert(known, r)
					end
				end
				idx.candidates[prop] = known
			end
			candidates = known
		end
		local pKey = phantom or ""
		for _, rule in candidates do
			if
				prop == nil
				and phantom
				and not Values.string(env.propertyOf(rule, "Selector")):find("::" .. phantom, 1, true)
			then
				continue
			end
			if idx.nested[rule] then
				unsupported "nested StyleRules"
			end
			local matches = false
			local remembered = frameMatches
			local byRule = if remembered then remembered[obj] else nil
			local byPhantom = if byRule then byRule[rule] else nil
			local cached = if byPhantom then byPhantom[pKey] else nil
			if cached ~= nil then
				matches = cached
			else
				local src = Values.string(env.propertyOf(rule, "Selector"))
				local sel = parsed[src]
				if sel == nil then
					sel = Selector.parse(src)
					parsed[src] = sel
				end
				for _, branch in sel do
					if branch.phantom == phantom and Selector.matches(branch, obj, hasTag, env) then
						matches = true
					end
				end
				if remembered then
					local ruleMap = byRule or {}
					remembered[obj] = ruleMap
					local phantomMap = byPhantom or {}
					ruleMap[rule] = phantomMap
					phantomMap[pKey] = matches
				end
			end
			if not matches then
				continue
			end
			present = true
			if prop then
				local prio = Values.number(env.propertyOf(rule, "Priority"))
				local ct = transitions[rule]
				local params = if ct then ct[prop] or ct["*"] else nil
				if params ~= nil then
					if prio == trPrio then
						unsupported("equal-priority transition " .. prop)
					end
					if trPrio == nil or prio > trPrio then
						trPrio, trVal = prio, params
					end
				end
				local vals = properties[rule]
				local val = if vals then vals[prop] else nil
				if val ~= nil then
					if winPrio == prio then
						unsupported("equal-priority property " .. prop)
					end
					if winPrio == nil or prio > winPrio then
						winPrio, result = prio, token(sheet, val)
					end
				end
			end
		end
		return sheet, result, present, token(sheet, trVal)
	end

	local function resolve(obj: Instance, prop: string?, phantom: string?): (Instance?, unknown, boolean, unknown)
		local values = if observed ~= nil then keptValues else frameValues
		if values == nil then
			return resolveFresh(obj, prop, phantom)
		end
		local entries = values[obj] or {}
		values[obj] = entries
		local key = (prop or "") .. "|" .. (phantom or "")
		local found = entries[key]
		if found == nil then
			local sheet, val, present, tr = resolveFresh(obj, prop, phantom)
			found = { sheet = sheet, value = val, present = present, transition = tr }
			entries[key] = found
		end
		return found.sheet, found.value, found.present, found.transition
	end

	local function animatedValue(obj: Instance, prop: string, phantom: string?): (Instance?, unknown)
		local sheet, target, _, params = resolve(obj, prop, phantom)
		if target == nil and phantom then
			target = env.defaultClassProperty(phantom, prop)
		end
		if sheet == nil then
			animated[obj] = nil
			return nil, target
		end
		local timing, key = Transition.timing(params), prop .. "|" .. (phantom or "")
		local entries = animated[obj] or {}
		animated[obj] = entries
		local entry: Animated? = entries[key]
		if entry == nil then
			observe()
			local created: Animated = {
				property = prop,
				phantom = phantom,
				motion = { target = target, origin = target, started = env.now() },
			}
			entry, entries[key] = created, created
		else
			Transition.retarget(entry.motion, target, timing, entry.dirty or env.now())
			entry.dirty, stale[entry] = nil, nil
		end
		local cur = assert(entry)
		transitioned[cur] = if timing ~= nil then obj else nil
		if Transition.running(cur.motion, env.now()) then
			timed[cur] = obj
		end
		return sheet, Transition.sample(cur.motion, env.now())
	end

	function refresh(quiet: boolean?)
		if staleSince == nil or quiet and staleSince >= env.now() then
			return
		end
		for entry, obj in pairs(stale) do
			if not env.isAlive(obj) then
				stale[entry], timed[entry], transitioned[entry], animated[obj] = nil, nil, nil, nil
			elseif quiet then
				pcall(animatedValue, obj, entry.property, entry.phantom)
			else
				animatedValue(obj, entry.property, entry.phantom)
			end
		end
		staleSince = nil
		for entry in pairs(stale) do
			if entry.dirty ~= nil and (staleSince == nil or entry.dirty < staleSince) then
				staleSince = entry.dirty
			end
		end
	end

	function observe()
		if observed ~= nil then
			return
		end
		observed = env.observe(function(event: Environment.Event)
			local obj, op = event.object, event.operation
			if isStyleNode(obj) then
				invalidate(obj)
			elseif
				op == "setParent"
				or op == "destroy" and watches[obj] ~= nil
				or op == "setProperty" and STYLE_MEMBERS[event.member or ""]
			then
				local now = env.now()
				if pendingAt == now then
					mark(obj)
				else
					refresh(true)
					dirty(obj)
					pendingAt = now
				end
			end
		end)
		writes = env.onMemberWrite(WATCHED_MEMBERS, function(obj: Instance)
			if env.isAlive(obj) then
				if isStyleNode(obj) then
					invalidate(obj)
				else
					mark(obj, nil, true)
				end
			end
		end)
		tags = env.tagChanged:Connect(function(obj: Instance, tag: string, present: boolean)
			previousTag = { object = obj, tag = tag, present = not present }
			refresh(true)
			previousTag = nil
			dirty(obj)
			refresh(true)
		end)
	end

	local function phantomValue(obj: Instance, className: string, prop: string): unknown
		if not PHANTOMS[className] then
			unsupported("phantom class " .. className)
		end
		local _, _, present = resolve(obj, nil, className)
		if not present then
			return nil
		end
		local _, value = animatedValue(obj, prop, className)
		return value
	end

	local function styled(obj: Instance, prop: string, selector: string?): unknown
		if selector then
			local className = selector:match "^::([%a_][%w_]*)$"
			if className == nil then
				unsupported "GetStyled selector argument"
			end
			local value = phantomValue(obj, assert(className), prop)
			if value == nil then
				error("GetStyled: phantom instance does not exist: " .. selector, 0)
			end
			return value
		end
		local memo = frameStyled
		local remembered = if memo and memo[obj] then memo[obj][prop] else nil
		if remembered ~= nil then
			return if env.isPropertyModified(obj, prop) then env.propertyOf(obj, prop) else remembered.value
		end
		local _, value = animatedValue(obj, prop, nil)
		if memo ~= nil then
			local entries = memo[obj] or {}
			memo[obj] = entries
			entries[prop] = { value = value }
		end
		local read = reads[obj] or {}
		reads[obj] = read
		if read[prop] == nil then
			local ruleSheet, target = resolve(obj, prop, nil)
			read[prop], dirtyReads[obj] = { sheet = ruleSheet, value = target }, true
			if ruleSheet ~= nil then
				observe()
			end
		end
		return if env.isPropertyModified(obj, prop) then env.propertyOf(obj, prop) else value
	end

	local function affectsGeometry(entry: Animated, obj: Instance): boolean
		local c = entry.phantom or obj.ClassName
		return not (entry.property:match "Color3$" or entry.property:match "Transparency$")
			and c ~= "UIGradient"
			and c ~= "UICorner"
			and c ~= "UIStroke"
	end

	return {
		styled = styled,
		component = function(obj: Instance, className: string, prop: string): unknown
			local physical = env.childWhichIsA(obj, className)
			return if physical then styled(physical, prop) else phantomValue(obj, className, prop)
		end,
		signal = function(obj: Instance, prop: string): Environment.Signal<()>
			local entries = watches[obj] or {}
			watches[obj] = entries
			if entries[prop] == nil then
				local sheet, value = animatedValue(obj, prop, nil)
				entries[prop] = { signal = env.newSignal(), sheet = sheet, value = value }
			end
			return entries[prop].signal
		end,
		step = function()
			refresh()
			local now = env.now()
			for entry, obj in pairs(timed) do
				dirtyWatches[obj] = true
				if not (entry.property:match "Color3$" or entry.property:match "Transparency$") then
					env.stampLayout(obj)
				end
				if stale[entry] == nil and not Transition.running(entry.motion, now) then
					timed[entry] = nil
				end
			end
			if observed == nil then
				for obj in watches do
					dirtyWatches[obj] = true
				end
				for obj in reads do
					dirtyReads[obj] = true
				end
			end
			for obj in table.clone(dirtyWatches) do
				dirtyWatches[obj] = nil
				local entries = watches[obj]
				if entries == nil then
					continue
				end
				if not env.isAlive(obj) then
					for _, w in entries do
						w.signal:DisconnectAll()
					end
					watches[obj] = nil
				else
					for prop, w in entries do
						local ok, sheet, value = pcall(animatedValue, obj, prop, nil)
						if not ok then
							dirtyWatches[obj] = true
							error(sheet, 0)
						end
						if sheet ~= w.sheet or value ~= w.value then
							w.sheet, w.value = sheet, value
							w.signal:Fire()
						end
					end
				end
			end
			for obj in table.clone(dirtyReads) do
				dirtyReads[obj] = nil
				local props = reads[obj]
				if props == nil then
					continue
				end
				if not env.isAlive(obj) or env.signalOf(obj, "StyledPropertiesChanged").connections() == 0 then
					reads[obj] = nil
				else
					local changed = false
					for prop, r in props do
						local ok, sheet, value = pcall(resolve, obj, prop, nil)
						if not ok then
							dirtyReads[obj] = true
							error(sheet, 0)
						end
						if sheet ~= r.sheet or value ~= r.value then
							r.sheet, r.value, changed = sheet, value, true
						end
					end
					if changed and env.isA(obj, "GuiObject") then
						env.fire(obj, "StyledPropertiesChanged")
					end
				end
			end
		end,
		cached = function(body: () -> ())
			if frameValues ~= nil then
				body()
				return
			end
			frameScopes, frameValues, frameStyled, frameMatches = {}, {}, {}, {}
			local ok, err = pcall(body)
			frameScopes, frameValues, frameStyled, frameMatches = nil, nil, nil, nil
			if not ok then
				error(err, 0)
			end
		end,
		close = function()
			for _, conn in { observed, tags, writes } do
				if conn then
					conn:Disconnect()
				end
			end
			observed, tags, writes = nil, nil, nil
			table.clear(keptValues)
			table.clear(keptScopes)
			table.clear(scopeRoots)
			table.clear(dirtyScopes)
			table.clear(animated)
			invalidate()
			for _, entries in pairs(watches) do
				for _, w in entries do
					w.signal:DisconnectAll()
				end
			end
			table.clear(watches)
			table.clear(reads)
		end,
		invalidate = invalidate,
		animating = function(geometryOnly: boolean?): boolean
			if not geometryOnly and next(stale) ~= nil then
				return true
			end
			if geometryOnly then
				for entry, obj in pairs(stale) do
					if affectsGeometry(entry, obj) then
						return true
					end
				end
			end
			local now = env.now()
			for entry, obj in pairs(timed) do
				if (not geometryOnly or affectsGeometry(entry, obj)) and Transition.running(entry.motion, now) then
					return true
				end
			end
			return false
		end,
	}
end

return { create = create }
