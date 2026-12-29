--!strict
local Assembly = require "./multiplayer-assembly"
local Environment = require "./environment"
local Every = require "./every"
local Tracking = require "./multiplayer-tracker"

type Instance = Environment.Instance
export type Side = Tracking.Side
export type Snapshot = Tracking.Snapshot
export type Tracker = Tracking.Tracker
type Operation = Tracking.Operation
type Stamps = Tracking.Stamps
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

local FIRST, LIVE, PHYSICS = Tracking.FIRST, Tracking.LIVE, Tracking.PHYSICS
local bucket, stampOf, weakKeys = Tracking.bucket, Tracking.stampOf, Tracking.weakKeys
local CERTAIN_SECONDS, WEAK_KV = 1, { __mode = "kvs" }
local CARRIED = string.split("Accoutrement BackpackItem BasePart Constraint JointInstance WeldConstraint", " ")

local function pushEntry<K, V>(map: { [K]: { V } }, key: K, value: V)
	local list = map[key]
	if list == nil then
		list = {}
		map[key] = list
	end
	list[#list + 1] = value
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
	local isLocal = Tracking.localProperties(env)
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
	local function attributes(facts: Environment.Facts): { [string]: unknown }
		local mapped: { [string]: unknown } = {}
		for name, value in facts.attributes do
			mapped[name] = attribute(value)
		end
		return mapped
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
			env.replaceAttributes(kept, attributes(facts))
			syncFacts(kept, facts, true)
		else
			local own, references: { [string]: unknown } = table.clone(facts), {}
			own.properties, own.attributes = {}, attributes(facts)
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
				Tracking.rethrow(ok, failure)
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

return { track = Tracking.track, mirror = mirror, LIVE = LIVE, FIRST = FIRST }
