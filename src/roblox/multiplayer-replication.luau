--!strict

local Environment = require "./environment"
local Names = require "./datatypes/names"
local Types = require "./place-types"

type Instance = Environment.Instance
type Sources = { [Instance]: string }
type Operation = {
	kind: "create" | "property" | "attribute" | "tag" | "hidden" | "parent" | "remove",
	object: Instance,
	member: string,
	value: unknown,
	parent: Instance?,
	facts: Environment.Facts?,
	restore: Environment.Restore?,
	subtree: { Instance },
	destroyed: boolean,
	scope: Scope,
	except: Instance?,
}
type Scope = Instance | true
type Entry = {
	kind: "enter" | "leave" | "property" | "attribute" | "tag" | "hidden" | "parent",
	object: Instance,
	member: string,
	scope: Scope,
	subtree: { Instance },
	destroyed: boolean,
	except: Instance?,
}
export type Side = { engine: Types.Engine, sources: Sources, refuse: (message: string) -> never }
export type Hooks = {
	created: (object: Instance) -> (),
	property: (object: Instance, member: string, value: unknown) -> boolean,
	removing: (object: Instance) -> (),
	owns: (serverPart: Instance) -> "client" | "other" | "automatic",
	carries: (serverObject: Instance) -> boolean,
	push: (serverObject: Instance, member: string, value: unknown) -> (),
}
export type Mirror = {
	apply: (batch: { Operation }) -> (),
	toServer: (Instance) -> Instance?,
	toClient: (Instance) -> Instance?,
	retired: (Instance) -> boolean,
	pair: (server: Instance, client: Instance) -> (),
	close: () -> (),
}
export type Snapshot = "first" | "rest"
type Channel = { player: Instance, send: (batch: { Operation }) -> () }
export type Tracker = {
	attach: (channel: Channel) -> (),
	detach: (player: Instance) -> (),
	snapshot: (player: Instance, part: Snapshot) -> { Operation },
	flush: () -> (),
	visible: (object: Instance, player: Instance) -> boolean,
	relay: (object: Instance, member: string, value: unknown, player: Instance) -> (),
	close: () -> (),
}

local FIRST = "ReplicatedFirst"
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
	Attachment = { "Position", "WorldCFrame", "WorldPosition", "WorldOrientation" },
	Humanoid = { "FloorMaterial", "Jump", "MoveDirection", "RootPart", "SeatPart" },
	Sound = { "IsLoaded", "IsPaused", "IsPlaying", "isPlaying", "PlaybackLoudness", "TimeLength", "TimePosition" },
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
	local game = engine.game
	local isLocal = localProperties(environment)
	local services: { [Instance]: "live" | "first" } = { [engine.service(FIRST)] = "first" }
	local tracked: { [Instance]: Scope } = {}
	local destroying: { [Instance]: boolean } = {}
	setmetatable(tracked, { __mode = "ks" })
	setmetatable(destroying, { __mode = "ks" })
	local function follow(object: Instance)
		if LOCAL_CLASSES[object.ClassName] then
			return
		end
		tracked[object] = true
		for _, child in environment.childrenOf(object) do
			follow(child)
		end
	end
	for _, name in LIVE do
		local service = engine.service(name)
		services[service] = "live"
		follow(service)
	end
	tracked[environment.root] = true
	local channels: { Channel } = {}
	local entries: { Entry } = {}
	local dirty: { [Instance]: { [string]: Entry } } = {}
	local relaying: { object: Instance, member: string, player: Instance }? = nil

	local function locate(object: Instance): (Scope?, "live" | "first" | nil)
		local owner: Instance? = nil
		local walk: Instance? = object
		while walk do
			local kind = services[walk]
			if kind then
				return owner or true, kind
			end
			if LOCAL_CLASSES[walk.ClassName] then
				return nil, nil
			end
			local parent = environment.parentOf(walk)
			if walk.ClassName == "PlayerGui" then
				owner = parent
			end
			walk = parent
		end
		return nil, nil
	end
	local function liveScope(object: Instance): Scope?
		local scope, kind = locate(object)
		return if kind == "live" then scope else nil
	end

	local function subtreeOf(object: Instance): { Instance }
		local objects: { Instance } = {}
		local function visit(current: Instance)
			if tracked[current] == nil then
				return
			end
			table.insert(objects, current)
			for _, child in environment.childrenOf(current) do
				visit(child)
			end
		end
		visit(object)
		return objects
	end

	local function push(kind: "enter" | "leave" | "parent", object: Instance, scope: Scope): Entry
		local entry: Entry = {
			kind = kind,
			object = object,
			member = "",
			scope = scope,
			subtree = {},
			destroyed = false,
			except = nil,
		}
		table.insert(entries, entry)
		return entry
	end

	local function mark(kind: "property" | "attribute" | "tag" | "hidden", object: Instance, member: string)
		local scope = tracked[object]
		if scope == nil or kind == "property" and isLocal(object, member) then
			return
		end
		local marks = dirty[object]
		if marks == nil then
			marks = {}
			dirty[object] = marks
		end
		local key = kind .. ":" .. member
		local relay = relaying
		local except = if relay and relay.object == object and relay.member == member then relay.player else nil
		local existing = marks[key]
		if existing then
			if existing.except ~= except then
				existing.except = nil
			end
			return
		end
		local entry: Entry = {
			kind = kind,
			object = object,
			member = member,
			scope = scope,
			subtree = {},
			destroyed = false,
			except = except,
		}
		marks[key] = entry
		table.insert(entries, entry)
	end

	local function moved(object: Instance)
		if services[object] ~= nil or object == game then
			return
		end
		local before, after = tracked[object], liveScope(object)
		if before ~= nil and before == after then
			push("parent", object, before)
			return
		end
		if before ~= nil then
			local entry = push("leave", object, before)
			entry.subtree = subtreeOf(object)
			entry.destroyed = destroying[object] == true
			for _, descendant in entry.subtree do
				tracked[descendant] = nil
				dirty[descendant] = nil
			end
		end
		if after ~= nil then
			push("enter", object, after)
		end
	end

	local connection = environment.onMutation(function(object, mutation, member)
		if mutation == "parent" then
			moved(object)
		elseif mutation == "destroy" then
			destroying[object] = true
		else
			mark(mutation, object, member)
		end
	end)

	local function operation(
		kind: "create" | "property" | "attribute" | "tag" | "hidden" | "parent" | "remove",
		object: Instance,
		scope: Scope
	): Operation
		return {
			kind = kind,
			object = object,
			member = "",
			value = nil,
			parent = nil,
			facts = nil,
			restore = nil,
			subtree = {},
			destroyed = false,
			scope = scope,
			except = nil,
		}
	end

	local function portable(object: Instance, member: string, value: unknown)
		if Names.kind(value) == "Content" and Names.fields(value).Object ~= nil then
			server.refuse(
				("unsupported_replication: %s.%s holds Content backed by an object"):format(
					object:GetFullName(),
					member
				)
			)
		end
	end

	local function create(object: Instance, scope: Scope): Operation
		local facts = environment.factsOf(object)
		for name, value in facts.properties do
			portable(object, name, value)
		end
		for name in table.clone(facts.properties) do
			if isLocal(object, name) then
				facts.properties[name] = nil
			end
		end
		local made = operation("create", object, scope)
		made.facts = facts
		made.parent = environment.parentOf(object)
		return made
	end

	local function describe(object: Instance, scope: Scope, batch: { Operation }, visit: (Instance, Scope) -> boolean)
		if LOCAL_CLASSES[object.ClassName] then
			return
		end
		local parent = environment.parentOf(object)
		local own: Scope = if object.ClassName == "PlayerGui" and parent ~= nil then parent else scope
		if not visit(object, own) then
			return
		end
		table.insert(batch, create(object, own))
		for _, child in environment.childrenOf(object) do
			describe(child, own, batch, visit)
		end
	end

	local function resolve(entry: Entry, batch: { Operation })
		local object = entry.object
		if entry.kind == "enter" then
			local scope = liveScope(object)
			if scope ~= nil and tracked[object] == nil then
				describe(object, scope, batch, function(member: Instance, own: Scope): boolean
					if tracked[member] ~= nil then
						return false
					end
					tracked[member] = own
					return true
				end)
			end
			return
		end
		if entry.kind == "leave" then
			local made = operation("remove", object, entry.scope)
			made.subtree = entry.subtree
			made.destroyed = entry.destroyed
			table.insert(batch, made)
			return
		end
		if tracked[object] == nil then
			return
		end
		if entry.kind == "parent" then
			local made = operation("parent", object, entry.scope)
			made.parent = environment.parentOf(object)
			table.insert(batch, made)
			return
		end
		if (dirty[object] or {})[entry.kind .. ":" .. entry.member] ~= entry then
			return
		end
		local made = operation(entry.kind, object, entry.scope)
		made.member = entry.member
		made.except = entry.except
		if entry.kind == "property" then
			made.value = environment.propertyOf(object, entry.member)
			portable(object, entry.member, made.value)
		elseif entry.kind == "attribute" then
			made.value = environment.attributeOf(object, entry.member)
		elseif entry.kind == "tag" then
			made.value = environment.hasTag(object, entry.member)
		else
			made.restore = environment.hiddenOf(object, entry.member)
		end
		table.insert(batch, made)
	end

	return {
		attach = function(channel: Channel)
			table.insert(channels, channel)
		end,
		detach = function(player: Instance)
			for index, channel in channels do
				if channel.player == player then
					table.remove(channels, index)
					return
				end
			end
		end,
		visible = function(object: Instance, player: Instance): boolean
			local scope = locate(object)
			return scope == true or scope == player
		end,
		relay = function(object: Instance, member: string, value: unknown, player: Instance)
			relaying = { object = object, member = member, player = player }
			local ok, failure = pcall(environment.poke, object, member, value)
			relaying = nil
			if not ok then
				error(failure, 0)
			end
		end,
		snapshot = function(player: Instance, part: Snapshot): { Operation }
			local batch: { Operation } = {}
			local function visit(_object: Instance, scope: Scope): boolean
				return scope == true or scope == player
			end
			if part == "first" then
				table.insert(batch, create(player, true))
				local gui = environment.childWhichIsA(player, "PlayerGui")
				if gui then
					table.insert(batch, create(gui, player))
				end
				describe(engine.service(FIRST), true, batch, visit)
				return batch
			end
			table.insert(batch, create(environment.root, true))
			for _, name in LIVE do
				describe(engine.service(name), true, batch, visit)
			end
			return batch
		end,
		flush = function()
			local pending = entries
			entries = {}
			local batch: { Operation } = {}
			for _, entry in pending do
				resolve(entry, batch)
			end
			table.clear(dirty)
			if #batch == 0 then
				return
			end
			for _, channel in channels do
				local selected: { Operation } = {}
				for _, item in batch do
					if (item.scope == true or item.scope == channel.player) and item.except ~= channel.player then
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
			table.clear(entries)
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
	local waiting: { [Instance]: { { object: Instance, member: string } } } = {}
	local awaited: { [Instance]: { [string]: Instance } } = {}
	setmetatable(awaited, { __mode = "ks" })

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

	local function settle(target: Instance, copy: Instance)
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

	local function create(item: Operation)
		local facts = assert(item.facts)
		local source = item.object
		local existing = forward[source]
		if existing then
			for name, value in facts.properties do
				local mapped = translate(existing, name, value)
				if environment.propertyOf(existing, name) ~= mapped then
					assign(existing, name, mapped)
				end
			end
			for name, value in facts.attributes do
				existing:SetAttribute(name, attribute(value))
			end
			for _, tag in facts.tags do
				environment.setTag(existing, tag, true)
			end
			for _, restore in facts.hidden do
				restore(environment, existing, toClient)
			end
			return
		end
		local parent = if item.parent then forward[item.parent] else nil
		if parent == nil or not environment.isAlive(parent) then
			return
		end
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
		for _, restore in facts.hidden do
			restore(environment, copy, toClient)
		end
		copy.Parent = parent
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

	local function perform(item: Operation)
		if item.kind == "create" then
			create(item)
			return
		elseif item.kind == "remove" then
			remove(item)
			return
		end
		local copy = forward[item.object]
		if copy == nil or not environment.isAlive(copy) then
			return
		end
		if item.kind == "property" then
			assign(copy, item.member, translate(copy, item.member, item.value))
		elseif item.kind == "attribute" then
			copy:SetAttribute(item.member, attribute(item.value))
		elseif item.kind == "tag" then
			environment.setTag(copy, item.member, item.value == true)
		elseif item.kind == "hidden" then
			if item.restore then
				item.restore(environment, copy, toClient)
			end
		else
			local parent = if item.parent then forward[item.parent] else nil
			if parent and environment.isAlive(parent) then
				copy.Parent = parent
			end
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

	local connection = environment.onMutation(function(object, mutation, member)
		if environment.scheduler.context() == tag then
			return
		end
		local source = backward[object]
		if source == nil then
			return
		end
		if mutation == "property" and PHYSICS[member] and environment.isA(object, "BasePart") then
			if object.Anchored == true or not object:IsDescendantOf(engine.service "Workspace") then
				return
			end
			local owner = hooks.owns(source)
			if owner == "client" then
				hooks.push(source, member, environment.propertyOf(object, member))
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
		retired = function(object: Instance): boolean
			return former[object] == true
		end,
		pair = pair,
		apply = function(batch: { Operation })
			local ok, failure = false, nil
			environment.scheduler.spawnTagged(tag, function()
				ok, failure = pcall(function(): nil
					for _, item in batch do
						perform(item)
					end
					return nil
				end)
			end)
			if not ok then
				error(failure, 0)
			end
		end,
		close = function()
			connection:Disconnect()
			table.clear(forward)
			table.clear(backward)
			table.clear(waiting)
		end,
	}
end

return { track = track, mirror = mirror, LIVE = table.freeze(LIVE), FIRST = FIRST }
