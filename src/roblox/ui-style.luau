--!strict

local Environment = require "./environment"
local Rules = require "./ui-style-rules"
local Values = require "./ui-values"
local Transition = require "./ui-style-transition"

type Instance = Environment.Instance
type Resolved = Rules.Resolved
export type Properties = Rules.Properties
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
type Scope = { read sheet: Instance?, read root: Instance? }
type Read = { read sheet: Instance?, read value: unknown }
type Watch = { signal: Environment.Signal<()>, sheet: Instance?, value: unknown }
type Animated = { property: string, phantom: string?, motion: Transition.Motion, dirty: number? }
local NOTHING = {}
local UNSTYLED: Scope = table.freeze { sheet = nil, root = nil }
local DEFAULTED: Read = table.freeze { sheet = nil, value = nil }
local PHANTOMS = { UIPadding = true, UICorner = true, UIStroke = true, UIGradient = true }
local STYLE_MEMBERS: { [string]: boolean } = { Name = true, GuiState = true, Interactable = true }
local WATCHED_MEMBERS = { "Name", "GuiState", "Interactable", "Parent", "Selector", "Priority", "StyleSheet" }

local unsupported, keyOf, paintsOnly = Rules.unsupported, Rules.keyOf, Transition.paintsOnly

local function create(
	env: Environment.Environment,
	properties: Properties,
	transitions: Properties,
	derives: { [Instance]: { Instance } }
): Controller
	local animated = Values.weak<<Instance, { [string]: Animated }>>()
	local timed = Values.weak<<Animated, Instance>>()
	local transitioned = Values.weak<<Animated, Instance>>()
	local stale = Values.weak<<Animated, Instance>>()
	local dirtyReads = Values.weak<<Instance, boolean>>()
	local dirtyWatches = Values.weak<<Instance, boolean>>()
	local keptValues = Values.weak<<Instance, { [string]: Resolved }>>()
	local keptScopes = Values.weak<<Instance, Scope>>()
	local dirtyScopes = Values.weak<<Instance, boolean>>()
	local watches = Values.weak<<Instance, { [string]: Watch }>>()
	local reads = Values.weak<<Instance, { [string]: Read }>>()
	local scopeRoots = Values.weak<<Instance, Instance>>()
	local refresh: (boolean?) -> () = function() end
	local observe: () -> () = function() end
	local connections: { Environment.Connection } = {}
	local previousTag: { object: Instance, tag: string, present: boolean }? = nil
	local pendingAt: number?, staleSince: number? = nil, nil
	local frameScopes: { [Instance]: Scope }? = nil
	local frameValues: { [Instance]: { [string]: Resolved } }? = nil
	local frameStyled: { [Instance]: { [string]: unknown } }? = nil
	local frameMatches: Rules.Matches? = nil
	local rules: Rules.Rules

	local function hasTag(obj: Instance, tag: string): boolean
		local p = previousTag
		return if p and p.object == obj and p.tag == tag then p.present else env.hasTag(obj, tag)
	end
	local function markObserved()
		for obj in reads do
			dirtyReads[obj] = true
		end
		for obj in watches do
			dirtyWatches[obj] = true
		end
	end
	local function mark(subtree: Instance?, within: ((Instance) -> boolean)?, keepAnim: boolean?)
		local now = env.now()
		staleSince = if keepAnim then staleSince else staleSince or now
		if subtree == nil then
			table.clear(keptValues)
			table.clear(keptScopes)
			markObserved()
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
	local function invalidate(obj: Instance?)
		if obj == nil then
			env.invalidateLayout()
			rules.forget()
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
		rules.forget(sheet)
		for root, linked in scopeRoots do
			if not env.isAlive(root) then
				scopeRoots[root] = nil
			elseif rules.dependsOn(linked, sheet, {}) then
				refresh(true)
				if not dirtyScopes[root] then
					dirty(root, function(d: Instance): boolean
						local nested = scopeRoots[d]
						return nested == nil or rules.dependsOn(nested, sheet, {})
					end)
					dirtyScopes[root] = true
				end
			end
		end
	end
	local function scope(obj: Instance): Instance?
		local scopes = if #connections > 0 then keptScopes else frameScopes
		local shared: Scope, cur: Instance?, last: Instance? = UNSTYLED, obj, nil
		while cur do
			local known = if scopes then scopes[cur] else nil
			if known then
				shared = known
				break
			end
			last = cur
			local found = Rules.linkedSheet(env, cur)
			if found then
				scopeRoots[cur], shared = found, { sheet = found, root = cur }
				break
			end
			cur = env.parentOf(cur)
		end
		if scopes and last then
			local visited: Instance? = obj
			while visited do
				scopes[visited] = shared
				visited = if visited == last then nil else env.parentOf(visited)
			end
		end
		if shared.root then
			dirtyScopes[shared.root] = nil
		end
		return shared.sheet
	end
	rules = Rules.create(env, {
		properties = properties,
		transitions = transitions,
		derives = derives,
		scope = scope,
		hasTag = hasTag,
		changed = invalidate,
	})

	local function resolve(obj: Instance, prop: string?, phantom: string?): Resolved
		local values = if #connections > 0 then keptValues else frameValues
		if values == nil then
			return rules.resolve(obj, prop, phantom, frameMatches)
		end
		local entries = values[obj] or {}
		values[obj] = entries
		local key = keyOf(prop, phantom)
		local found = entries[key] or rules.resolve(obj, prop, phantom, frameMatches)
		entries[key] = found
		return found
	end

	local function animatedValue(obj: Instance, prop: string, phantom: string?): (Instance?, unknown)
		local resolved = resolve(obj, prop, phantom)
		local sheet, target = resolved.sheet, resolved.value
		if target == nil and phantom then
			target = env.defaultClassProperty(phantom, prop)
		end
		if sheet == nil then
			animated[obj] = nil
			return nil, target
		end
		local timing, key = Transition.timing(resolved.transition), keyOf(prop, phantom)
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
		if #connections > 0 then
			return
		end
		local observed = env.observe(function(event: Environment.Event)
			local obj, op = event.object, event.operation
			if Rules.isStyleNode(env, obj) then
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
		local writes = env.onMemberWrite(WATCHED_MEMBERS, function(obj: Instance)
			if env.isAlive(obj) then
				if Rules.isStyleNode(env, obj) then
					invalidate(obj)
				else
					mark(obj, nil, true)
				end
			end
		end)
		local tags = env.tagChanged:Connect(function(obj: Instance, tag: string, present: boolean)
			previousTag = { object = obj, tag = tag, present = not present }
			refresh(true)
			previousTag = nil
			dirty(obj)
			refresh(true)
		end)
		connections = { observed, writes, tags }
	end

	local function phantomValue(obj: Instance, className: string, prop: string): unknown
		if not PHANTOMS[className] then
			unsupported("phantom class " .. className)
		end
		if not resolve(obj, nil, className).present then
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
		local scopes = if #connections > 0 then keptScopes else frameScopes
		if scopes and scopes[obj] == UNSTYLED then
			local own = env.authoredOf(obj, prop)
			local read = reads[obj] or {}
			animated[obj], reads[obj] = nil, read
			if read[prop] == nil then
				read[prop], dirtyReads[obj] = DEFAULTED, true
			end
			return own
		end
		local memo = frameStyled
		local values = if memo then memo[obj] else nil
		local remembered = if values then values[prop] else nil
		if remembered ~= nil then
			local own, modified = env.authoredOf(obj, prop)
			return if modified then own elseif remembered == NOTHING then nil else remembered
		end
		local _, value = animatedValue(obj, prop, nil)
		if memo ~= nil then
			local entries = memo[obj] or {}
			memo[obj] = entries
			entries[prop] = if value == nil then NOTHING else value
		end
		local read = reads[obj] or {}
		reads[obj] = read
		if read[prop] == nil then
			local resolved = resolve(obj, prop, nil)
			read[prop], dirtyReads[obj] = { sheet = resolved.sheet, value = resolved.value }, true
			if resolved.sheet ~= nil then
				observe()
			end
		end
		local own, modified = env.authoredOf(obj, prop)
		return if modified then own else value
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
				if not paintsOnly(entry.property) then
					env.stampLayout(obj)
				end
				if stale[entry] == nil and not Transition.running(entry.motion, now) then
					timed[entry] = nil
				end
			end
			if #connections == 0 then
				markObserved()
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
				if not env.isAlive(obj) or env.listenersOf(obj, "StyledPropertiesChanged") == 0 then
					reads[obj] = nil
				else
					local changed = false
					for prop, r in props do
						local ok, resolved = pcall(resolve, obj, prop, nil)
						if not ok then
							dirtyReads[obj] = true
							error(resolved, 0)
						end
						if resolved.sheet ~= r.sheet or r ~= DEFAULTED and resolved.value ~= r.value then
							props[prop], changed = { sheet = resolved.sheet, value = resolved.value }, true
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
			for _, connection in connections do
				connection:Disconnect()
			end
			connections = {}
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
			for entry, obj in pairs(stale) do
				if not geometryOnly or Transition.affectsGeometry(entry.property, entry.phantom or obj.ClassName) then
					return true
				end
			end
			local now = env.now()
			for entry, obj in pairs(timed) do
				if
					(not geometryOnly or Transition.affectsGeometry(entry.property, entry.phantom or obj.ClassName))
					and Transition.running(entry.motion, now)
				then
					return true
				end
			end
			return false
		end,
	}
end

return { create = create }
