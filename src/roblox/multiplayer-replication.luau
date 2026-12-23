--!strict
local Assembly = require "./multiplayer-assembly"
local Environment = require "./environment"
local Every = require "./every"
local Names = require "./datatypes/names"
local Types = require "./place-types"

type Instance = Environment.Instance
type Sources = { [Instance]: string }
type Stamps = { [string]: number }
type Change = "property" | "attribute" | "tag" | "hidden"
type Kind = Change | "create" | "parent" | "remove" | "message"
type Scope = Instance | "everyone" | "first"
type Operation = {
	kind: Kind,
	object: Instance,
	scope: Scope,
	member: string?,
	value: unknown,
	parent: Instance?,
	facts: Environment.Facts?,
	stamps: Stamps?,
	stamp: number?,
	restore: Environment.Restore?,
	subtree: { Instance }?,
	destroyed: boolean?,
	except: Instance?,
	dropped: boolean?,
	run: (() -> ())?,
}
export type Side = { engine: Types.Engine, sources: Sources, refuse: (message: string) -> never }
export type Hooks = {
	created: (object: Instance) -> (),
	property: (object: Instance, member: string, value: unknown) -> boolean,
	removing: (object: Instance) -> (),
	owns: (serverPart: Instance) -> "client" | "other" | "automatic",
	carries: (serverObject: Instance) -> boolean,
	push: (serverObject: Instance, member: string, value: unknown, stamp: number) -> (),
	destroyedAt: (serverObject: Instance) -> number?,
}
export type Mirror = {
	apply: (batch: { Operation }) -> (),
	toServer: (Instance) -> Instance?,
	toClient: (Instance) -> Instance?,
	receivedByServer: (Instance) -> Instance?,
	receivedByClient: (Instance) -> Instance?,
	retired: (Instance) -> boolean,
	pair: (server: Instance, client: Instance) -> (),
	close: () -> (),
}
export type Snapshot = "first" | "rest"
type Channel = { player: Instance, loaded: boolean, send: (batch: { Operation }) -> () }
export type Tracker = {
	attach: (channel: Channel) -> (),
	loaded: (player: Instance) -> (),
	detach: (player: Instance) -> (),
	snapshot: (player: Instance, part: Snapshot) -> { Operation },
	flush: () -> (),
	visible: (object: Instance, player: Instance) -> boolean,
	relay: (object: Instance, member: string, value: unknown, player: Instance, stamp: number) -> (),
	resend: (object: Instance, member: string) -> (),
	mark: () -> number,
	lead: (object: Instance, mark: number) -> (),
	post: (player: Instance, run: () -> ()) -> boolean,
	destroyedAt: (object: Instance) -> number?,
	close: () -> (),
}

local FIRST, CERTAIN_SECONDS = "ReplicatedFirst", 1
local WEAK_K, WEAK_KV = { __mode = "ks" }, { __mode = "kvs" }
local LIVE = string.split(
	"Players Workspace Lighting MaterialService ReplicatedStorage StarterGui StarterPack StarterPlayer Teams SoundService TextChatService LocalizationService",
	" "
)
local LOCAL_CLASSES: { [string]: boolean } = { Camera = true, PlayerScripts = true }
local TEXT_LOCAL, MOD_LOCAL = "ContentText TextBounds TextFits", "LocalTransparencyModifier"
local LOCAL_PROPERTIES: { [string]: string } = {
	Instance = "Parent archivable Sandboxed IsInSandbox UniqueId",
	Object = "ClassName className",
	Players = "BubbleChat CharacterAutoLoads ClassicChat LocalPlayer localPlayer NumPlayers numPlayers PreferredPlayers",
	Player = "DataComplexity DataReady FollowUserId LocaleId",
	Workspace = "CurrentCamera DistributedGameTime InsertPoint Terrain",
	BasePart = "Position Orientation Rotation LocalTransparencyModifier ReceiveAge AssemblyCenterOfMass AssemblyMass AssemblyRootPart Mass",
	Attachment = "Position Orientation WorldCFrame WorldPosition WorldOrientation",
	Humanoid = "FloorMaterial Jump MoveDirection RootPart SeatPart",
	Sound = "IsLoaded IsPaused IsPlaying isPlaying PlaybackLoudness TimeLength",
	GuiBase2d = "AbsolutePosition AbsoluteRotation AbsoluteSize",
	GuiObject = "GuiState",
	UIGridStyleLayout = "AbsoluteContentSize",
	UIGridLayout = "AbsoluteCellCount AbsoluteCellSize",
	ScrollingFrame = "AbsoluteCanvasSize AbsoluteWindowSize",
	TextLabel = TEXT_LOCAL,
	TextButton = TEXT_LOCAL,
	TextBox = TEXT_LOCAL,
	BasePlayerGui = "CurrentScreenOrientation",
	ParticleEmitter = MOD_LOCAL,
	Beam = MOD_LOCAL,
	Trail = MOD_LOCAL,
	Decal = MOD_LOCAL,
}
local PHYSICS: { [string]: boolean } = { AssemblyAngularVelocity = true, AssemblyLinearVelocity = true, CFrame = true }
local CARRIED = string.split("Accoutrement BackpackItem BasePart Constraint JointInstance WeldConstraint", " ")

local function weakKeys(list: { unknown })
	for _, t in list do
		assert(type(t) == "table")
		setmetatable(t, WEAK_K)
	end
end
local function bucket<K, V>(map: { [K]: { [string]: V } }, key: K): { [string]: V }
	local t = map[key]
	if t == nil then
		t = {}
		map[key] = t
	end
	return t
end
local function pushEntry<K, V>(map: { [K]: { V } }, key: K, value: V)
	local list = map[key]
	if list == nil then
		list = {}
		map[key] = list
	end
	list[#list + 1] = value
end
local function stampOf(map: { [Instance]: Stamps }, object: Instance, member: string): number
	local stamps = map[object]
	return if stamps then stamps[member] or 0 else 0
end
local function localProperties(env: Environment.Environment): (Instance, string) -> boolean
	local known: { [string]: { [string]: boolean } } = {}
	return function(object: Instance, member: string): boolean
		local names = known[object.ClassName]
		if names == nil then
			names = {}
			for className, members in LOCAL_PROPERTIES do
				if env.isA(object, className) then
					for name in string.gmatch(members, "%S+") do
						names[name] = true
					end
				end
			end
			known[object.ClassName] = names
		end
		return names[member] == true
	end
end
local function reaches(scope: Scope, player: Instance): boolean
	return scope == "everyone" or scope == "first" or scope == player
end
local function rethrow(ok: boolean, failure: unknown)
	if not ok then
		error(failure, 0)
	end
end

local function track(server: Side): Tracker
	local engine, env = server.engine, server.engine.environment
	local isLocal = localProperties(env)
	local services: { [Instance]: Scope } = { [engine.service(FIRST)] = "first" }
	local scopes: { [Instance]: Scope }, places: { [Instance]: Instance } = {}, {}
	local destroyed: { [Instance]: number }, writes: { [Instance]: Stamps } = {}, {}
	weakKeys { scopes, places, destroyed, writes }
	for _, name in LIVE do
		services[engine.service(name)] = "everyone"
	end
	local function follow(object: Instance, parent: Instance?, scope: Scope)
		if LOCAL_CLASSES[object.ClassName] then
			return
		end
		scopes[object], places[object] = scope, parent
		for _, child in env.childrenOf(object) do
			follow(child, object, scope)
		end
	end
	for service, scope in services do
		if scope ~= "first" then
			follow(service, nil, scope)
		end
	end
	scopes[env.root] = "everyone"
	local channels: { Channel }, journal: { Operation } = {}, {}
	local fresh: { [Instance]: boolean }, dirty: { [Instance]: { [string]: Operation } } = {}, {}
	local relaying: { object: Instance, member: string, player: Instance }? = nil
	local function wrote(object: Instance, member: string)
		local s = bucket(writes, object)
		s[member] = (s[member] or 0) + 1
	end
	local function ownScope(object: Instance, scope: Scope): Scope
		local parent = env.parentOf(object)
		return if object.ClassName == "PlayerGui" and parent ~= nil then parent else scope
	end
	local function note(kind: Kind, object: Instance, scope: Scope): Operation
		local made: Operation = { kind = kind, object = object, scope = scope }
		journal[#journal + 1] = made
		return made
	end
	local function mark(kind: Change, object: Instance, member: string)
		local scope = scopes[object]
		if scope == nil or kind == "property" and isLocal(object, member) then
			return
		end
		local relay, except: Instance? = relaying, nil
		if relay and relay.object == object and relay.member == member then
			except, relaying = relay.player, nil
		elseif kind == "property" and PHYSICS[member] and env.isA(object, "BasePart") then
			wrote(object, member)
		end
		if fresh[object] then
			return
		end
		local marks, key = bucket(dirty, object), kind .. ":" .. member
		local existing = marks[key]
		if existing then
			existing.except = if existing.except == except then except else nil
			return
		end
		local made = note(kind, object, scope)
		made.member, made.except, marks[key] = member, except, made
	end
	local function forget(object: Instance, gone: { Instance })
		scopes[object], places[object], fresh[object] = nil, nil, nil
		local marks = dirty[object]
		if marks then
			dirty[object] = nil
			for _, made in marks do
				made.dropped = true
			end
		end
		if env.isA(object, "BasePart") then
			for member in PHYSICS do
				wrote(object, member)
			end
		end
		gone[#gone + 1] = object
		for _, child in env.childrenOf(object) do
			if places[child] == object then
				forget(child, gone)
			end
		end
	end
	local function place(object: Instance)
		if services[object] ~= nil or LOCAL_CLASSES[object.ClassName] then
			return
		end
		local parent = env.parentOf(object)
		local around = if parent then scopes[parent] else nil
		local before, after = scopes[object], if around then ownScope(object, around) else nil
		if before ~= nil and before ~= after then
			local subtree: { Instance }, made = {}, note("remove", object, before)
			made.destroyed, made.subtree = destroyed[object] ~= nil, subtree
			forget(object, subtree)
		end
		if after == nil or parent == nil then
			return
		end
		local previous = places[object]
		places[object] = parent
		if scopes[object] == nil then
			scopes[object], fresh[object] = after, true
			note("create", object, after).parent = parent
			for _, child in env.childrenOf(object) do
				place(child)
			end
		elseif previous ~= parent then
			note("parent", object, after).parent = parent
		end
	end
	local connection = env.onMutation(function(object, mutation, member)
		if mutation == "parent" then
			place(object)
		elseif mutation == "destroy" then
			destroyed[object] = env.now()
		else
			mark(mutation, object, member)
		end
	end)
	local function portable(object: Instance, member: string, value: unknown): boolean
		if Names.kind(value) ~= "Content" or Names.fields(value).Object == nil then
			return true
		end
		pcall(
			server.refuse,
			("unsupported_replication: %s.%s holds Content backed by an object"):format(object:GetFullName(), member)
		)
		return false
	end
	local function describe(made: Operation)
		local object = made.object
		local facts, stamps = env.factsOf(object), writes[object]
		for name, value in table.clone(facts.properties) do
			if isLocal(object, name) or not portable(object, name, value) then
				facts.properties[name] = nil
			end
		end
		made.facts, made.stamps = facts, if stamps then table.clone(stamps) else nil
	end
	local function present(object: Instance, scope: Scope): Operation
		local made: Operation = { kind = "create", object = object, scope = scope, parent = env.parentOf(object) }
		describe(made)
		return made
	end
	local function survey(object: Instance, scope: Scope, player: Instance, batch: { Operation })
		local own = ownScope(object, scope)
		if LOCAL_CLASSES[object.ClassName] or not reaches(own, player) then
			return
		end
		batch[#batch + 1] = present(object, own)
		for _, child in env.childrenOf(object) do
			survey(child, own, player, batch)
		end
	end
	return {
		attach = function(channel: Channel)
			channels[#channels + 1] = channel
		end,
		destroyedAt = function(object: Instance): number?
			return destroyed[object]
		end,
		detach = function(player: Instance)
			for index, channel in channels do
				if channel.player == player then
					table.remove(channels, index)
					return
				end
			end
		end,
		loaded = function(player: Instance)
			for _, channel in channels do
				channel.loaded = channel.loaded or channel.player == player
			end
		end,
		visible = function(object: Instance, player: Instance): boolean
			local owner: Instance?, walk: Instance? = nil, object
			while walk do
				local scope = services[walk]
				if scope then
					return reaches(owner or scope, player)
				elseif LOCAL_CLASSES[walk.ClassName] then
					return false
				end
				local parent = env.parentOf(walk)
				owner, walk = if walk.ClassName == "PlayerGui" then parent else owner, parent
			end
			return false
		end,
		relay = function(object: Instance, member: string, value: unknown, player: Instance, stamp: number)
			if stamp < stampOf(writes, object, member) then
				return
			end
			relaying = { object = object, member = member, player = player }
			local ok, failure = pcall(env.poke, object, member, value)
			relaying = nil
			rethrow(ok, failure)
		end,
		resend = function(object: Instance, member: string)
			mark("property", object, member)
		end,
		mark = function(): number
			return #journal
		end,
		lead = function(object: Instance, since: number)
			local leading: { Operation }, following: { Operation }, seen: { [Instance]: "led" | "kept" } = {}, {}, {}
			for index = since + 1, #journal do
				local made = journal[index]
				local parent = made.parent
				if
					made.kind == "create"
					and (made.object == object or parent ~= nil and seen[parent] == "led")
					and seen[made.object] == nil
				then
					seen[made.object] = "led"
					leading[#leading + 1] = made
				else
					seen[made.object] = "kept"
					if made.subtree then
						for _, descendant in made.subtree do
							seen[descendant] = "kept"
						end
					end
					following[#following + 1] = made
				end
			end
			table.move(leading, 1, #leading, since + 1, journal)
			table.move(following, 1, #following, since + #leading + 1, journal)
		end,
		post = function(player: Instance, run: () -> ()): boolean
			for _, channel in channels do
				if channel.player == player then
					note("message", player, player).run = run
					return true
				end
			end
			return false
		end,
		snapshot = function(player: Instance, part: Snapshot): { Operation }
			local batch: { Operation } = {}
			if part == "first" then
				batch[1] = present(player, "everyone")
				local gui = env.childWhichIsA(player, "PlayerGui")
				if gui then
					batch[2] = present(gui, player)
				end
				survey(engine.service(FIRST), "first", player, batch)
				return batch
			end
			batch[1] = present(env.root, "everyone")
			for _, name in LIVE do
				survey(engine.service(name), "everyone", player, batch)
			end
			return batch
		end,
		flush = function()
			local pending, batch: { Operation } = journal, {}
			journal = {}
			table.clear(fresh)
			table.clear(dirty)
			for _, made in pending do
				local object, kind, keep = made.object, made.kind, not made.dropped
				if keep and kind == "create" then
					describe(made)
				elseif keep and kind == "property" then
					local member = assert(made.member)
					made.value, made.stamp = env.propertyOf(object, member), stampOf(writes, object, member)
					keep = portable(object, member, made.value)
				elseif keep and kind == "attribute" then
					made.value = env.attributeOf(object, assert(made.member))
				elseif keep and kind == "tag" then
					made.value = env.hasTag(object, assert(made.member))
				elseif keep and kind == "hidden" then
					made.restore = env.hiddenOf(object, assert(made.member))
				end
				if keep then
					batch[#batch + 1] = made
				end
			end
			if #batch == 0 then
				return
			end
			for _, channel in channels do
				local selected: { Operation } = {}
				for _, item in batch do
					if
						item.except ~= channel.player
						and reaches(item.scope, channel.player)
						and (
							channel.loaded
							or item.kind == "message"
							or item.object == channel.player
							or item.object.ClassName == "PlayerGui"
						)
					then
						selected[#selected + 1] = item
					end
				end
				if #selected > 0 then
					channel.send(selected)
				end
			end
		end,
		close = function()
			connection:Disconnect()
			table.clear(channels)
			table.clear(journal)
			table.clear(dirty)
		end,
	}
end

local function mirror(server: Side, client: Side, hooks: Hooks): Mirror
	local engine, env, tag = client.engine, client.engine.environment, {}
	local forward: { [Instance]: Instance }, backward: { [Instance]: Instance } = {}, {}
	local former: { [Instance]: boolean }, origins: { [Instance]: Instance } = {}, {}
	local certain: { { source: Instance, copy: Instance, at: number } }, certainHead = {}, 1
	local waiting: { [Instance]: { { object: Instance, member: string } } } = {}
	local awaited: { [Instance]: { [string]: Instance } }, made: { [Instance]: boolean } = {}, {}
	local stored: { [Instance]: Instance }, applied: { [Instance]: Stamps } = {}, {}
	local concealed: { [Instance]: { [string]: Environment.Restore } } = {}
	local unseen: { [Instance]: { { object: Instance, name: string } } } = {}
	weakKeys { former, awaited, made, stored, concealed, applied }
	setmetatable(origins, WEAK_KV)
	local isLocal = localProperties(env)
	local function pair(source: Instance, copy: Instance)
		forward[source], backward[copy] = copy, source
	end
	pair(server.engine.environment.root, env.root)
	pair(server.engine.game, engine.game)
	pair(server.engine.service(FIRST), engine.service(FIRST))
	for _, name in LIVE do
		pair(server.engine.service(name), engine.service(name))
	end
	local function translate(object: Instance, member: string, value: unknown): unknown
		local expected = awaited[object]
		if expected then
			expected[member] = nil
		end
		if not Environment.isInstance(value) then
			return value
		end
		local target = Environment.assertInstance(value)
		local copy = forward[target]
		if copy == nil then
			pushEntry(waiting, target, { object = object, member = member })
			bucket(awaited, object)[member] = target
		end
		return copy
	end
	local function attribute(value: unknown): unknown
		return if Environment.isInstance(value) then forward[Environment.assertInstance(value)] else value
	end
	local function assign(object: Instance, member: string, value: unknown)
		if not hooks.property(object, member, value) then
			env.poke(object, member, value)
		end
	end
	local function reveal(object: Instance, name: string, restore: Environment.Restore)
		bucket(concealed, object)[name] = restore
		restore(env, object, function(target: Instance): Instance?
			local counterpart = forward[target]
			if counterpart == nil then
				pushEntry(unseen, target, { object = object, name = name })
			end
			return counterpart
		end)
	end
	local function syncFacts(copy: Instance, facts: Environment.Facts, fullReset: boolean)
		if fullReset then
			local current = env.factsOf(copy)
			for name in current.properties do
				if facts.properties[name] == nil and not isLocal(copy, name) then
					assign(copy, name, env.defaultPropertyOf(copy, name))
				end
			end
			for name in current.attributes do
				if facts.attributes[name] == nil then
					copy:SetAttribute(name, nil)
				end
			end
			for _, name in current.tags do
				if not table.find(facts.tags, name) then
					env.setTag(copy, name, false)
				end
			end
		end
		for name, value in facts.properties do
			local mapped = translate(copy, name, value)
			if env.propertyOf(copy, name) ~= mapped then
				assign(copy, name, mapped)
			end
		end
		for name, value in facts.attributes do
			copy:SetAttribute(name, attribute(value))
		end
		for _, name in facts.tags do
			env.setTag(copy, name, true)
		end
		for name, restore in facts.hidden do
			reveal(copy, name, restore)
		end
	end
	local function received(source: Instance?): Instance
		local copy = if source then forward[source] else nil
		if copy == nil then
			error(
				("replication_order: %s has not reached this client"):format(source and source:GetFullName() or "nil"),
				0
			)
		end
		return copy
	end
	local function create(item: Operation)
		local facts, source = assert(item.facts), item.object
		applied[source] = item.stamps
		local existing, owner = forward[source], if item.parent then forward[item.parent] else nil
		local moved = existing ~= nil and made[existing] and owner ~= nil and env.parentOf(existing) ~= owner
		if existing and (not moved or not env.isAlive(existing)) then
			if env.isAlive(existing) then
				syncFacts(existing, facts, made[existing] == true)
			end
			return
		end
		local parent, kept, copy: Instance = received(item.parent), existing or stored[source], env.root
		if kept and env.isAlive(kept) then
			copy, stored[source], former[kept], origins[kept] = kept, nil, nil, nil
			pair(source, kept)
			for _, child in env.childrenOf(kept) do
				if former[child] or existing and backward[child] then
					child.Parent = nil
				end
			end
			local attributes: { [string]: unknown } = {}
			for name, value in facts.attributes do
				attributes[name] = attribute(value)
			end
			env.replaceAttributes(kept, attributes)
			syncFacts(kept, facts, true)
		else
			local own, references: { [string]: unknown } = table.clone(facts), {}
			own.properties, own.attributes = {}, {}
			for name, value in facts.attributes do
				own.attributes[name] = attribute(value)
			end
			for name, value in facts.properties do
				if Environment.isInstance(value) then
					references[name] = value
				else
					own.properties[name] = value
				end
			end
			copy = env.adopt(own)
			made[copy] = true
			pair(source, copy)
			local cls = source.ClassName
			if
				cls == "ModuleScript"
				or cls == "LocalScript"
				or cls == "Script" and tostring(source.RunContext) == "Enum.RunContext.Client"
			then
				client.sources[copy] = server.sources[source]
			end
			for name, value in references do
				local mapped = translate(copy, name, value)
				if mapped ~= nil then
					env.poke(copy, name, mapped)
				end
			end
			for name, restore in facts.hidden do
				reveal(copy, name, restore)
			end
		end
		if env.isAlive(parent) then
			copy.Parent = parent
		end
		if copy.ClassName == "Terrain" then
			env.poke(engine.service "Workspace", "Terrain", copy)
		end
		local missing, entries = unseen[source], waiting[source]
		if missing then
			unseen[source] = nil
			for _, entry in missing do
				local latest = concealed[entry.object]
				if latest and env.isAlive(entry.object) then
					reveal(entry.object, entry.name, latest[entry.name])
				end
			end
		end
		if entries then
			waiting[source] = nil
			for _, entry in entries do
				local expected = awaited[entry.object]
				if expected and expected[entry.member] == source then
					expected[entry.member] = nil
					if env.isAlive(entry.object) then
						assign(entry.object, entry.member, copy)
					end
				end
			end
		end
		hooks.created(copy)
	end
	local function refuseUncertain(side: Side, object: Instance): never
		return side.refuse(
			("unsupported_remote_argument: %s was destroyed more than %d second ago, so only the garbage collector of the engine decides whether it arrives; send its name instead"):format(
				object:GetFullName(),
				CERTAIN_SECONDS
			)
		)
	end
	local function uncertain(source: Instance): boolean
		local at = hooks.destroyedAt(source)
		return at ~= nil and env.now() - at > CERTAIN_SECONDS
	end
	local function perform(item: Operation)
		local kind = item.kind
		if kind == "create" then
			create(item)
			return
		elseif kind == "remove" then
			local copy = forward[item.object]
			if copy and env.isAlive(copy) then
				hooks.removing(copy)
			end
			if item.subtree then
				local now = env.now()
				for _, source in item.subtree do
					local counterpart = forward[source]
					if counterpart then
						forward[source], backward[counterpart], former[counterpart] = nil, nil, true
						stored[source], origins[counterpart] = counterpart, source
						certain[#certain + 1] = { source = source, copy = counterpart, at = now }
					end
				end
			end
			if copy and env.isAlive(copy) then
				if item.destroyed then
					copy:Destroy()
				else
					copy.Parent = nil
				end
			end
			return
		end
		local copy = received(item.object)
		if not env.isAlive(copy) then
			return
		end
		if kind == "property" then
			local member = assert(item.member)
			if item.stamp and item.stamp > 0 then
				bucket(applied, item.object)[member] = item.stamp
			end
			assign(copy, member, translate(copy, member, item.value))
		elseif kind == "attribute" then
			copy:SetAttribute(assert(item.member), attribute(item.value))
		elseif kind == "tag" then
			env.setTag(copy, assert(item.member), item.value == true)
		elseif kind == "hidden" and item.restore then
			reveal(copy, assert(item.member), item.restore)
		elseif kind == "parent" then
			local parent = received(item.parent)
			copy.Parent = if env.isAlive(parent) then parent else nil
		end
	end
	local assemblies = Assembly.create(engine)
	local function push(object: Instance, source: Instance, member: string)
		hooks.push(source, member, env.propertyOf(object, member), stampOf(applied, source, member))
	end
	local connection = env.onMutation(function(object, mutation, member)
		local source = if env.scheduler.context() == tag then nil else backward[object]
		if source == nil then
			return
		end
		if mutation == "property" and member == "Anchored" and env.isA(object, "BasePart") then
			if not assemblies.grounded(object) then
				for _, part in assemblies.of(object) do
					local partSource = backward[part]
					if partSource and hooks.owns(partSource) == "client" then
						for prop in PHYSICS do
							push(part, partSource, prop)
						end
					end
				end
			end
		elseif mutation == "property" and PHYSICS[member] and env.isA(object, "BasePart") then
			if not object:IsDescendantOf(engine.service "Workspace") or assemblies.grounded(object) then
				return
			end
			local owner = hooks.owns(source)
			if owner == "client" then
				push(object, source, member)
			elseif owner == "automatic" then
				local msg = ("unsupported_replication: a client set %s of %s, whose network owner is automatic; anchor the part or call SetNetworkOwner on the server"):format(
					member,
					object:GetFullName()
				)
				client.refuse(msg)
			end
		elseif
			mutation == "property"
			and member == "Health"
			and object.ClassName == "Humanoid"
			and hooks.carries(source)
		then
			client.refuse(
				("unsupported_replication: a client set the health of its own character %s; the engine may replicate that and it is not modelled, so change it on the server"):format(
					object:GetFullName()
				)
			)
		elseif (mutation == "parent" or mutation == "destroy") and hooks.carries(source) then
			for _, className in CARRIED do
				if env.isA(object, className) then
					client.refuse(
						("unsupported_replication: a client moved or destroyed %s in its own character or Backpack; the engine may replicate that and it is not modelled"):format(
							object:GetFullName()
						)
					)
				end
			end
		end
	end)
	return {
		toServer = function(object: Instance): Instance?
			return backward[object]
		end,
		toClient = function(object: Instance): Instance?
			return forward[object]
		end,
		receivedByServer = function(object: Instance): Instance?
			local source = backward[object] or origins[object]
			if source == nil and former[object] or source ~= nil and uncertain(source) then
				return refuseUncertain(client, object)
			end
			return source
		end,
		receivedByClient = function(object: Instance): Instance?
			local copy = forward[object]
			if copy == nil and stored[object] ~= nil and uncertain(object) then
				return refuseUncertain(server, object)
			end
			return copy or stored[object]
		end,
		retired = function(object: Instance): boolean
			return former[object] == true
		end,
		pair = pair,
		apply = function(batch: { Operation })
			local now = env.now()
			while certainHead <= #certain and certain[certainHead].at + CERTAIN_SECONDS < now do
				certainHead += 1
			end
			if certainHead > 1 then
				local kept: { { source: Instance, copy: Instance, at: number } } = {}
				if certainHead <= #certain then
					table.move(certain, certainHead, #certain, 1, kept)
				end
				certain, certainHead = kept, 1
			end
			local steps: { { Operation } } = {}
			for index, item in batch do
				local previous, latest = batch[index - 1], steps[#steps]
				if latest and previous.kind ~= "message" and item.kind ~= "message" then
					latest[#latest + 1] = item
				else
					steps[#steps + 1] = { item }
				end
			end
			Every.run(steps, function(step: { Operation })
				local message = step[1].run
				if message then
					message()
					return
				end
				local ok, failure = false, nil
				env.scheduler.spawnTagged(tag, function()
					ok, failure = pcall(function()
						Every.run(step, perform)
					end)
				end)
				rethrow(ok, failure)
			end)
		end,
		close = function()
			connection:Disconnect()
			assemblies.close()
			table.clear(forward)
			table.clear(backward)
			table.clear(waiting)
			table.clear(stored)
			table.clear(certain)
			table.clear(unseen)
		end,
	}
end

return { track = track, mirror = mirror, LIVE = table.freeze(LIVE), FIRST = FIRST }
