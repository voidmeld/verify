--!strict

local Assembly = require "./multiplayer-assembly"
local Environment = require "./environment"
local Every = require "./every"
local Names = require "./datatypes/names"
local Types = require "./place-types"

type Instance = Environment.Instance
type Sources = { [Instance]: string }
type Stamps = { [string]: number }
type Operation = {
	kind: Kind,
	object: Instance,
	member: string,
	value: unknown,
	parent: Instance?,
	facts: Environment.Facts?,
	stamps: Stamps?,
	stamp: number,
	restore: Environment.Restore?,
	subtree: { Instance },
	destroyed: boolean,
	scope: Scope,
	except: Instance?,
	dropped: boolean,
	run: (() -> ())?,
}
type Change = "property" | "attribute" | "tag" | "hidden"
type Kind = Change | "create" | "parent" | "remove" | "message"
type Scope = Instance | "everyone" | "first"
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

local FIRST = "ReplicatedFirst"
local CERTAIN_SECONDS = 1
local LIVE = {
	"Players",
	"Workspace",
	"Lighting",
	"MaterialService",
	"ReplicatedStorage",
	"StarterGui",
	"StarterPack",
	"StarterPlayer",
	"Teams",
	"SoundService",
	"TextChatService",
	"LocalizationService",
}
local LOCAL_CLASSES: { [string]: boolean } = { Camera = true, PlayerScripts = true }
local LOCAL_PROPERTIES: { [string]: { string } } = {
	Instance = { "Parent", "archivable", "Sandboxed", "IsInSandbox", "UniqueId" },
	Object = { "ClassName", "className" },
	Players = {
		"BubbleChat",
		"CharacterAutoLoads",
		"ClassicChat",
		"LocalPlayer",
		"localPlayer",
		"NumPlayers",
		"numPlayers",
		"PreferredPlayers",
	},
	Player = { "DataComplexity", "DataReady", "FollowUserId", "LocaleId" },
	Workspace = { "CurrentCamera", "DistributedGameTime", "InsertPoint", "Terrain" },
	BasePart = {
		"Position",
		"Orientation",
		"Rotation",
		"LocalTransparencyModifier",
		"ReceiveAge",
		"AssemblyCenterOfMass",
		"AssemblyMass",
		"AssemblyRootPart",
		"Mass",
	},
	Attachment = { "Position", "Orientation", "WorldCFrame", "WorldPosition", "WorldOrientation" },
	Humanoid = { "FloorMaterial", "Jump", "MoveDirection", "RootPart", "SeatPart" },
	Sound = { "IsLoaded", "IsPaused", "IsPlaying", "isPlaying", "PlaybackLoudness", "TimeLength" },
	GuiBase2d = { "AbsolutePosition", "AbsoluteRotation", "AbsoluteSize" },
	GuiObject = { "GuiState" },
	UIGridStyleLayout = { "AbsoluteContentSize" },
	UIGridLayout = { "AbsoluteCellCount", "AbsoluteCellSize" },
	ScrollingFrame = { "AbsoluteCanvasSize", "AbsoluteWindowSize" },
	TextLabel = { "ContentText", "TextBounds", "TextFits" },
	TextButton = { "ContentText", "TextBounds", "TextFits" },
	TextBox = { "ContentText", "TextBounds", "TextFits" },
	BasePlayerGui = { "CurrentScreenOrientation" },
	ParticleEmitter = { "LocalTransparencyModifier" },
	Beam = { "LocalTransparencyModifier" },
	Trail = { "LocalTransparencyModifier" },
	Decal = { "LocalTransparencyModifier" },
}
local PHYSICS: { [string]: boolean } = {
	AssemblyAngularVelocity = true,
	AssemblyLinearVelocity = true,
	CFrame = true,
}
local CARRIED = { "Accoutrement", "BackpackItem", "BasePart", "Constraint", "JointInstance", "WeldConstraint" }

local function localProperties(environment: Environment.Environment): (Instance, string) -> boolean
	local known: { [string]: { [string]: boolean } } = {}
	return function(object: Instance, member: string): boolean
		local names = known[object.ClassName]
		if names == nil then
			names = {}
			for className, members in LOCAL_PROPERTIES do
				if environment.isA(object, className) then
					for _, name in members do
						names[name] = true
					end
				end
			end
			known[object.ClassName] = names
		end
		return names[member] == true
	end
end

local function runsOnClient(object: Instance): boolean
	return object.ClassName == "ModuleScript"
		or object.ClassName == "LocalScript"
		or object.ClassName == "Script" and tostring(object.RunContext) == "Enum.RunContext.Client"
end

local function track(server: Side): Tracker
	local engine = server.engine
	local environment = engine.environment
	local isLocal = localProperties(environment)
	local services: { [Instance]: Scope } = { [engine.service(FIRST)] = "first" }
	local scopes: { [Instance]: Scope } = {}
	local places: { [Instance]: Instance } = {}
	local destroyed: { [Instance]: number } = {}
	setmetatable(scopes, { __mode = "ks" })
	setmetatable(places, { __mode = "ks" })
	setmetatable(destroyed, { __mode = "ks" })
	for _, name in LIVE do
		services[engine.service(name)] = "everyone"
	end
	local function follow(object: Instance, parent: Instance?, scope: Scope)
		if LOCAL_CLASSES[object.ClassName] then
			return
		end
		scopes[object] = scope
		if parent then
			places[object] = parent
		end
		for _, child in environment.childrenOf(object) do
			follow(child, object, scope)
		end
	end
	for service, scope in services do
		if scope ~= "first" then
			follow(service, nil, scope)
		end
	end
	scopes[environment.root] = "everyone"
	local channels: { Channel } = {}
	local journal: { Operation } = {}
	local fresh: { [Instance]: boolean } = {}
	local dirty: { [Instance]: { [string]: Operation } } = {}
	local relaying: { object: Instance, member: string, player: Instance }? = nil
	local writes: { [Instance]: Stamps } = {}
	setmetatable(writes, { __mode = "ks" })

	local function wrote(object: Instance, member: string)
		local stamps = writes[object] or {}
		writes[object] = stamps
		local count: number = stamps[member] or 0
		stamps[member] = count + 1
	end

	local function scopeOf(object: Instance): Scope?
		local owner: Instance? = nil
		local walk: Instance? = object
		while walk do
			local scope = services[walk]
			if scope then
				return owner or scope
			end
			if LOCAL_CLASSES[walk.ClassName] then
				return nil
			end
			local parent = environment.parentOf(walk)
			if walk.ClassName == "PlayerGui" then
				owner = parent
			end
			walk = parent
		end
		return nil
	end

	local function ownScope(object: Instance, scope: Scope): Scope
		local parent = environment.parentOf(object)
		return if object.ClassName == "PlayerGui" and parent ~= nil then parent else scope
	end

	local function operation(kind: Kind, object: Instance, scope: Scope): Operation
		return {
			kind = kind,
			object = object,
			member = "",
			value = nil,
			parent = nil,
			facts = nil,
			stamps = nil,
			stamp = 0,
			restore = nil,
			subtree = {},
			destroyed = false,
			scope = scope,
			except = nil,
			dropped = false,
			run = nil,
		}
	end

	local function note(kind: Kind, object: Instance, scope: Scope): Operation
		local made = operation(kind, object, scope)
		table.insert(journal, made)
		return made
	end

	local function mark(kind: Change, object: Instance, member: string)
		local scope = scopes[object]
		if scope == nil or kind == "property" and isLocal(object, member) then
			return
		end
		local relay = relaying
		local except: Instance? = nil
		if relay and relay.object == object and relay.member == member then
			except = relay.player
			relaying = nil
		elseif kind == "property" and PHYSICS[member] and environment.isA(object, "BasePart") then
			wrote(object, member)
		end
		if fresh[object] then
			return
		end
		local marks = dirty[object]
		if marks == nil then
			marks = {}
			dirty[object] = marks
		end
		local key = kind .. ":" .. member
		local existing = marks[key]
		if existing then
			if existing.except ~= except then
				existing.except = nil
			end
			return
		end
		local made = note(kind, object, scope)
		made.member, made.except = member, except
		marks[key] = made
	end

	local function forget(object: Instance, gone: { Instance })
		scopes[object], places[object], fresh[object] = nil, nil, nil
		local marks: { [string]: Operation } = dirty[object] or {}
		dirty[object] = nil
		for _, made in marks do
			made.dropped = true
		end
		if environment.isA(object, "BasePart") then
			for member in PHYSICS do
				wrote(object, member)
			end
		end
		table.insert(gone, object)
		for _, child in environment.childrenOf(object) do
			if places[child] == object then
				forget(child, gone)
			end
		end
	end

	local function place(object: Instance)
		if services[object] ~= nil or LOCAL_CLASSES[object.ClassName] then
			return
		end
		local parent = environment.parentOf(object)
		local around = if parent then scopes[parent] else nil
		local before, after = scopes[object], if around then ownScope(object, around) else nil
		if before ~= nil and before ~= after then
			local made = note("remove", object, before)
			made.destroyed = destroyed[object] ~= nil
			forget(object, made.subtree)
		end
		if after == nil or parent == nil then
			return
		end
		local previous = places[object]
		places[object] = parent
		if scopes[object] == nil then
			scopes[object], fresh[object] = after, true
			note("create", object, after).parent = parent
			for _, child in environment.childrenOf(object) do
				place(child)
			end
		elseif previous ~= parent then
			note("parent", object, after).parent = parent
		end
	end

	local connection = environment.onMutation(function(object, mutation, member)
		if mutation == "parent" then
			place(object)
		elseif mutation == "destroy" then
			destroyed[object] = environment.now()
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
		local facts = environment.factsOf(object)
		for name, value in table.clone(facts.properties) do
			if isLocal(object, name) or not portable(object, name, value) then
				facts.properties[name] = nil
			end
		end
		made.facts = facts
		local stamps = writes[object]
		made.stamps = if stamps then table.clone(stamps) else nil
	end

	local function present(object: Instance, scope: Scope): Operation
		local made = operation("create", object, scope)
		made.parent = environment.parentOf(object)
		describe(made)
		return made
	end

	local function reaches(scope: Scope, player: Instance): boolean
		return scope == "everyone" or scope == "first" or scope == player
	end

	local function survey(object: Instance, scope: Scope, player: Instance, batch: { Operation })
		local own = ownScope(object, scope)
		if LOCAL_CLASSES[object.ClassName] or not reaches(own, player) then
			return
		end
		table.insert(batch, present(object, own))
		for _, child in environment.childrenOf(object) do
			survey(child, own, player, batch)
		end
	end

	local function complete(made: Operation): boolean
		local object, member = made.object, made.member
		if made.dropped then
			return false
		elseif made.kind == "create" then
			describe(made)
		elseif made.kind == "property" then
			made.value = environment.propertyOf(object, member)
			made.stamp = (writes[object] or {})[member] or 0
			return portable(object, member, made.value)
		elseif made.kind == "attribute" then
			made.value = environment.attributeOf(object, member)
		elseif made.kind == "tag" then
			made.value = environment.hasTag(object, member)
		elseif made.kind == "hidden" then
			made.restore = environment.hiddenOf(object, member)
		end
		return true
	end

	local function collect(): { Operation }
		local pending = journal
		journal = {}
		table.clear(fresh)
		table.clear(dirty)
		local batch: { Operation } = {}
		for _, made in pending do
			if complete(made) then
				table.insert(batch, made)
			end
		end
		return batch
	end

	local function wanted(item: Operation, channel: Channel): boolean
		if item.except == channel.player or not reaches(item.scope, channel.player) then
			return false
		end
		return channel.loaded
			or item.kind == "message"
			or item.object == channel.player
			or item.object.ClassName == "PlayerGui"
	end

	return {
		attach = function(channel: Channel)
			table.insert(channels, channel)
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
				if channel.player == player then
					channel.loaded = true
				end
			end
		end,
		visible = function(object: Instance, player: Instance): boolean
			local scope = scopeOf(object)
			return scope ~= nil and reaches(scope, player)
		end,
		relay = function(object: Instance, member: string, value: unknown, player: Instance, stamp: number)
			if stamp < ((writes[object] or {})[member] or 0) then
				return
			end
			relaying = { object = object, member = member, player = player }
			local ok, failure = pcall(environment.poke, object, member, value)
			relaying = nil
			if not ok then
				error(failure, 0)
			end
		end,
		resend = function(object: Instance, member: string)
			mark("property", object, member)
		end,
		mark = function(): number
			return #journal
		end,
		lead = function(object: Instance, since: number)
			local leading: { Operation }, following: { Operation } = {}, {}
			local seen: { [Instance]: "led" | "kept" } = {}
			for index = since + 1, #journal do
				local made = journal[index]
				local parent = made.parent
				local own = made.object == object or parent ~= nil and seen[parent] == "led"
				if made.kind == "create" and own and seen[made.object] == nil then
					seen[made.object] = "led"
					table.insert(leading, made)
				else
					seen[made.object] = "kept"
					for _, descendant in made.subtree do
						seen[descendant] = "kept"
					end
					table.insert(following, made)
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
				table.insert(batch, present(player, "everyone"))
				local gui = environment.childWhichIsA(player, "PlayerGui")
				if gui then
					table.insert(batch, present(gui, player))
				end
				survey(engine.service(FIRST), "first", player, batch)
				return batch
			end
			table.insert(batch, present(environment.root, "everyone"))
			for _, name in LIVE do
				survey(engine.service(name), "everyone", player, batch)
			end
			return batch
		end,
		flush = function()
			local batch = collect()
			if #batch == 0 then
				return
			end
			for _, channel in channels do
				local selected: { Operation } = {}
				for _, item in batch do
					if wanted(item, channel) then
						table.insert(selected, item)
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
	local engine = client.engine
	local environment = engine.environment
	local tag = {}
	local forward: { [Instance]: Instance } = {}
	local backward: { [Instance]: Instance } = {}
	local former: { [Instance]: boolean } = {}
	setmetatable(former, { __mode = "ks" })
	local origins: { [Instance]: Instance } = {}
	setmetatable(origins, { __mode = "kvs" })
	local certain: { { source: Instance, copy: Instance, at: number } } = {}
	local waiting: { [Instance]: { { object: Instance, member: string } } } = {}
	local awaited: { [Instance]: { [string]: Instance } } = {}
	setmetatable(awaited, { __mode = "ks" })
	local made: { [Instance]: boolean } = {}
	setmetatable(made, { __mode = "ks" })
	local stored: { [Instance]: Instance } = {}
	setmetatable(stored, { __mode = "ks" })
	local concealed: { [Instance]: { [string]: Environment.Restore } } = {}
	setmetatable(concealed, { __mode = "ks" })
	local applied: { [Instance]: Stamps } = {}
	setmetatable(applied, { __mode = "ks" })
	local unseen: { [Instance]: { { object: Instance, name: string } } } = {}
	local isLocal = localProperties(environment)

	local function toClient(object: Instance): Instance?
		return forward[object]
	end
	local function pair(source: Instance, copy: Instance)
		forward[source], backward[copy] = copy, source
	end
	pair(server.engine.environment.root, environment.root)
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
			local entries = waiting[target] or {}
			waiting[target] = entries
			table.insert(entries, { object = object, member = member })
			local pending = expected or {}
			awaited[object] = pending
			pending[member] = target
		end
		return copy
	end

	local function attribute(value: unknown): unknown
		return if Environment.isInstance(value) then forward[Environment.assertInstance(value)] else value
	end

	local function assign(object: Instance, member: string, value: unknown)
		if not hooks.property(object, member, value) then
			environment.poke(object, member, value)
		end
	end

	local function reveal(object: Instance, name: string, restore: Environment.Restore)
		local latest = concealed[object] or {}
		concealed[object] = latest
		latest[name] = restore
		restore(environment, object, function(target: Instance): Instance?
			local counterpart = forward[target]
			if counterpart == nil then
				local missing = unseen[target] or {}
				unseen[target] = missing
				table.insert(missing, { object = object, name = name })
			end
			return counterpart
		end)
	end

	local function settle(target: Instance, copy: Instance)
		local missing: { { object: Instance, name: string } } = unseen[target] or {}
		unseen[target] = nil
		for _, entry in missing do
			local latest = concealed[entry.object]
			if latest and environment.isAlive(entry.object) then
				reveal(entry.object, entry.name, latest[entry.name])
			end
		end
		local entries = waiting[target]
		if entries == nil then
			return
		end
		waiting[target] = nil
		for _, entry in entries do
			local expected = awaited[entry.object]
			if expected and expected[entry.member] == target then
				expected[entry.member] = nil
				if environment.isAlive(entry.object) then
					assign(entry.object, entry.member, copy)
				end
			end
		end
	end

	local function refresh(copy: Instance, facts: Environment.Facts)
		for name, value in facts.properties do
			local mapped = translate(copy, name, value)
			if environment.propertyOf(copy, name) ~= mapped then
				assign(copy, name, mapped)
			end
		end
		for name, value in facts.attributes do
			copy:SetAttribute(name, attribute(value))
		end
		for _, name in facts.tags do
			environment.setTag(copy, name, true)
		end
		for name, restore in facts.hidden do
			reveal(copy, name, restore)
		end
	end

	local function reset(copy: Instance, facts: Environment.Facts)
		local current = environment.factsOf(copy)
		for name in current.properties do
			if facts.properties[name] == nil and not isLocal(copy, name) then
				assign(copy, name, environment.defaultPropertyOf(copy, name))
			end
		end
		for name in current.attributes do
			if facts.attributes[name] == nil then
				copy:SetAttribute(name, nil)
			end
		end
		for _, name in current.tags do
			if not table.find(facts.tags, name) then
				environment.setTag(copy, name, false)
			end
		end
		refresh(copy, facts)
	end

	local function make(source: Instance, facts: Environment.Facts): Instance
		local own = table.clone(facts)
		own.properties = {}
		own.attributes = {}
		for name, value in facts.attributes do
			own.attributes[name] = attribute(value)
		end
		local references: { [string]: unknown } = {}
		for name, value in facts.properties do
			if Environment.isInstance(value) then
				references[name] = value
			else
				own.properties[name] = value
			end
		end
		local copy = environment.adopt(own)
		made[copy] = true
		pair(source, copy)
		if runsOnClient(source) then
			client.sources[copy] = server.sources[source]
		end
		for name, value in references do
			local mapped = translate(copy, name, value)
			if mapped ~= nil then
				environment.poke(copy, name, mapped)
			end
		end
		for name, restore in facts.hidden do
			reveal(copy, name, restore)
		end
		return copy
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
		local facts = assert(item.facts)
		local source = item.object
		applied[source] = item.stamps
		local existing = forward[source]
		local owner = if item.parent then forward[item.parent] else nil
		local moved = existing ~= nil and made[existing] and owner ~= nil and environment.parentOf(existing) ~= owner
		if existing and (not moved or not environment.isAlive(existing)) then
			if environment.isAlive(existing) then
				if made[existing] then
					reset(existing, facts)
				else
					refresh(existing, facts)
				end
			end
			return
		end
		local parent = received(item.parent)
		local kept = existing or stored[source]
		local copy: Instance
		if kept and environment.isAlive(kept) then
			copy = kept
			stored[source], former[kept], origins[kept] = nil, nil, nil
			pair(source, kept)
			for _, child in environment.childrenOf(kept) do
				if former[child] or existing and backward[child] then
					child.Parent = nil
				end
			end
			local attributes: { [string]: unknown } = {}
			for name, value in facts.attributes do
				attributes[name] = attribute(value)
			end
			environment.replaceAttributes(kept, attributes)
			reset(kept, facts)
		else
			copy = make(source, facts)
		end
		if environment.isAlive(parent) then
			copy.Parent = parent
		end
		if copy.ClassName == "Terrain" then
			environment.poke(engine.service "Workspace", "Terrain", copy)
		end
		settle(source, copy)
		hooks.created(copy)
	end

	local function remove(item: Operation)
		local copy = forward[item.object]
		if copy and environment.isAlive(copy) then
			hooks.removing(copy)
		end
		for _, source in item.subtree do
			local counterpart = forward[source]
			if counterpart then
				forward[source], backward[counterpart] = nil, nil
				former[counterpart] = true
				stored[source], origins[counterpart] = counterpart, source
				table.insert(certain, { source = source, copy = counterpart, at = environment.now() })
			end
		end
		if copy and environment.isAlive(copy) then
			if item.destroyed then
				copy:Destroy()
			else
				copy.Parent = nil
			end
		end
	end

	local function expire()
		local now = environment.now()
		while #certain > 0 and certain[1].at + CERTAIN_SECONDS < now do
			table.remove(certain, 1)
		end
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
		return at ~= nil and environment.now() - at > CERTAIN_SECONDS
	end

	local function perform(item: Operation)
		if item.kind == "create" then
			create(item)
			return
		elseif item.kind == "remove" then
			remove(item)
			return
		end
		local copy = received(item.object)
		if not environment.isAlive(copy) then
			return
		end
		if item.kind == "property" then
			if item.stamp > 0 then
				local stamps = applied[item.object] or {}
				applied[item.object] = stamps
				stamps[item.member] = item.stamp
			end
			assign(copy, item.member, translate(copy, item.member, item.value))
		elseif item.kind == "attribute" then
			copy:SetAttribute(item.member, attribute(item.value))
		elseif item.kind == "tag" then
			environment.setTag(copy, item.member, item.value == true)
		elseif item.kind == "hidden" then
			if item.restore then
				reveal(copy, item.member, item.restore)
			end
		else
			local parent = received(item.parent)
			copy.Parent = if environment.isAlive(parent) then parent else nil
		end
	end

	local function carried(object: Instance): boolean
		for _, className in CARRIED do
			if environment.isA(object, className) then
				return true
			end
		end
		return false
	end

	local assemblies = Assembly.create(engine)
	local function push(object: Instance, source: Instance, member: string)
		hooks.push(source, member, environment.propertyOf(object, member), (applied[source] or {})[member] or 0)
	end
	local function released(object: Instance)
		if assemblies.grounded(object) then
			return
		end
		for _, part in assemblies.of(object) do
			local source = backward[part]
			if source and hooks.owns(source) == "client" then
				for member in PHYSICS do
					push(part, source, member)
				end
			end
		end
	end
	local connection = environment.onMutation(function(object, mutation, member)
		if environment.scheduler.context() == tag then
			return
		end
		local source = backward[object]
		if source == nil then
			return
		end
		if mutation == "property" and member == "Anchored" and environment.isA(object, "BasePart") then
			released(object)
		elseif mutation == "property" and PHYSICS[member] and environment.isA(object, "BasePart") then
			if not object:IsDescendantOf(engine.service "Workspace") or assemblies.grounded(object) then
				return
			end
			local owner = hooks.owns(source)
			if owner == "client" then
				push(object, source, member)
			elseif owner == "automatic" then
				client.refuse(
					("unsupported_replication: a client set %s of %s, whose network owner is automatic; anchor the part or call SetNetworkOwner on the server"):format(
						member,
						object:GetFullName()
					)
				)
			end
		elseif mutation == "property" and member == "Health" and object.ClassName == "Humanoid" then
			if hooks.carries(source) then
				client.refuse(
					("unsupported_replication: a client set the health of its own character %s; the engine may replicate that and it is not modelled, so change it on the server"):format(
						object:GetFullName()
					)
				)
			end
		elseif (mutation == "parent" or mutation == "destroy") and carried(object) then
			if hooks.carries(source) then
				client.refuse(
					("unsupported_replication: a client moved or destroyed %s in its own character or Backpack; the engine may replicate that and it is not modelled"):format(
						object:GetFullName()
					)
				)
			end
		end
	end)

	return {
		toServer = function(object: Instance): Instance?
			return backward[object]
		end,
		toClient = toClient,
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
			expire()
			local steps: { { Operation } } = {}
			for index, item in batch do
				local previous = batch[index - 1]
				local latest = steps[#steps]
				if latest and previous.kind ~= "message" and item.kind ~= "message" then
					table.insert(latest, item)
				else
					table.insert(steps, { item })
				end
			end
			Every.run(steps, function(step: { Operation })
				local message = step[1].run
				if message then
					message()
					return
				end
				local ok, failure = false, nil
				environment.scheduler.spawnTagged(tag, function()
					ok, failure = pcall(function(): nil
						Every.run(step, perform)
						return nil
					end)
				end)
				if not ok then
					error(failure, 0)
				end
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
