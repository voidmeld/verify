--!strict
local Environment = require "./environment"
local Names = require "./datatypes/names"
local Types = require "./place-types"

type Instance = Environment.Instance
export type Stamps = { [string]: number }
type Change = "property" | "attribute" | "tag" | "hidden"
type Kind = Change | "create" | "parent" | "remove" | "message"
type Scope = Instance | "everyone" | "first"
export type Operation = {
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
export type Side = { engine: Types.Engine, sources: { [Instance]: string }, refuse: (message: string) -> never }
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

local WEAK_K = { __mode = "ks" }
local FIRST = "ReplicatedFirst"
local LIVE = string.split(
	"Players Workspace Lighting MaterialService ReplicatedStorage StarterGui StarterPack StarterPlayer Teams SoundService TextChatService LocalizationService",
	" "
)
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
local LOCAL_CLASSES: { [string]: boolean } = { Camera = true, PlayerScripts = true }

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
local function rethrow(ok: boolean, failure: unknown)
	if not ok then
		error(failure, 0)
	end
end
local function reaches(scope: Scope, player: Instance): boolean
	return scope == "everyone" or scope == "first" or scope == player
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

return {
	track = track,
	FIRST = FIRST,
	LIVE = table.freeze(LIVE),
	PHYSICS = PHYSICS,
	bucket = bucket,
	localProperties = localProperties,
	rethrow = rethrow,
	stampOf = stampOf,
	weakKeys = weakKeys,
}
