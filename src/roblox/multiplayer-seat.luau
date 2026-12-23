--!strict
local Characters = require "./multiplayer-characters"
local Courier = require "./multiplayer-courier"
local DeviceProfiles = require "./device-profiles"
local Environment = require "./environment"
local FixtureBridge = require "./fixture-bridge"
local Generator = require "../core/random"
local InputHost = require "./input-host"
local MultiplayerTypes = require "./multiplayer-types"
local Ownership = require "./multiplayer-ownership"
local PlaceBoot = require "./place-boot"
local PlaceRuntime = require "./place-runtime"
local Remotes = require "./multiplayer-remotes"
local Replication = require "./multiplayer-replication"
local Scheduler = require "./scheduler"
local Scripts = require "./multiplayer-scripts"
local TeleportFakes = require "./teleport-fakes"
local Types = require "./place-types"
local UiLayout = require "./ui-layout"

type Instance = Types.Instance
type Client = MultiplayerTypes.Client
type Network = MultiplayerTypes.Network
type Seat = MultiplayerTypes.Seat
type Stage = MultiplayerTypes.Stage
type Subject = MultiplayerTypes.Subject
export type World<B> = {
	config: MultiplayerTypes.Config,
	deps: MultiplayerTypes.Deps<B>,
	seed: number,
	group: Scheduler.Group,
	courier: Courier.Courier,
	server: Remotes.Side,
	sources: { [Instance]: string },
	remotes: Remotes.Remotes,
	ownership: Ownership.Ownership,
	newBridge: (actor: string, layout: UiLayout.Options?) -> (FixtureBridge.Bridge, Scheduler.Scheduler),
	identify: (engine: Types.Engine) -> (),
	refuser: (actor: string) -> (string) -> never,
	runner: (engine: Types.Engine, actor: string, alive: () -> boolean) -> MultiplayerTypes.Run,
	reach: (seat: Seat, stage: Stage) -> (),
	depart: (actor: string) -> (),
	post: (player: Instance, run: () -> ()) -> boolean,
	destroyedAt: (object: Instance) -> number?,
}
export type Visit = { subject: Subject, actor: string, ordinal: number, visit: number }

local DEFAULT_VIEWPORT = { x = 1280, y = 720 }
local WEAK_K = { __mode = "ks" }
local SERVER_SERVICES: { [string]: { string } } = {
	DataStoreService = { "GetDataStore", "GetOrderedDataStore", "GetGlobalDataStore" },
	MemoryStoreService = { "GetHashMap" },
}
local MSG_METHODS = { "PublishAsync", "SubscribeAsync" }
local OWNER_METHODS = { "SetNetworkOwner", "SetNetworkOwnershipAuto", "GetNetworkOwner" }

local function serverOnly(service: string, method: string): (Instance) -> never
	local msg = ("%s:%s can only be called from the server"):format(service, method)
	return function(_obj: Instance): never
		error(msg, 0)
	end
end
local function ownerServerOnly(): never
	error("Network Ownership API can only be called from the Server", 0)
end
local function makePlayer(eng: Types.Engine, subject: Subject, children: { string }): (Instance, Instance)
	local env, plr = eng.environment, eng.newInstance("Player", true)
	env.poke(plr, "Name", subject.name)
	env.poke(plr, "DisplayName", subject.name)
	env.poke(plr, "UserId", subject.userId)
	local gui = PlaceBoot.named(eng, "PlayerGui", "PlayerGui", plr)
	for _, cls in children do
		PlaceBoot.named(eng, cls, cls, plr)
	end
	return plr, gui
end

local function create<B>(world: World<B>, visit: Visit): Seat
	local subject, actor, ordinal = visit.subject, visit.actor, visit.ordinal
	local cfg, deps, seed = world.config, world.deps, world.seed
	local group, courier, remotes, ownership = world.group, world.courier, world.remotes, world.ownership
	local server, workspace = world.server.engine, world.server.engine.service "Workspace"
	local profile = if subject.device then DeviceProfiles.get(subject.device) else nil
	assert(profile == nil or subject.viewport == nil, "choose a client device or a viewport, not both")
	local viewport = if profile then { x = profile.width, y = profile.height } else subject.viewport or DEFAULT_VIEWPORT

	local placed: Types.SeatRuntime?, interface: Instance? = nil, nil
	local bridge, member = world.newBridge(actor, {
		roots = function(): { Instance }
			return if interface then { interface } else {}
		end,
		viewport = function()
			local s = assert(placed).device().viewport
			return { X = s[1], Y = s[2] }
		end,
		screenArea = function(screen: Instance)
			return assert(placed).screenArea(screen)
		end,
	})
	local eng = bridge.placeEngine()
	local env: Environment.Environment = eng.environment
	world.identify(eng)
	local layout = assert(bridge.layout, "newBridge must pass options.layout to the bridge of a client")
	local label = actor .. ":" .. tostring(visit.visit)
	local chosen: Network = subject.network or cfg.network or {}
	local network: Network = table.clone(chosen)
	network.seed = network.seed or seed

	local serverPlayer, serverGui = makePlayer(server, subject, { "Backpack", "StarterGear" })
	if subject.joinData then
		TeleportFakes.setJoinData(server.environment, serverPlayer, subject.joinData)
	end

	local bound: { mirror: Replication.Mirror?, seat: Seat? } = {}
	local function seated(): Seat
		return assert(bound.seat, "the client is still joining")
	end
	local function mirrored(): Replication.Mirror
		return assert(bound.mirror, "the client is still joining")
	end
	local refuse = world.refuser(actor)
	local lanes = {
		up = courier.lane(label .. ":up:state", "state", network),
		reliable = courier.lane(label .. ":up:reliable", "reliable", network),
		down = courier.lane(label .. ":down:reliable", "state", network),
	}
	local unreliable = {
		up = courier.lane(label .. ":up:unreliable", "unreliable", network),
		down = courier.lane(label .. ":down:unreliable", "unreliable", network),
	}
	local clientLink: Remotes.Link = {
		actor = actor,
		engine = eng,
		tag = { source = "network" },
		refuse = refuse,
		player = serverPlayer,
		up = { reliable = lanes.reliable, unreliable = unreliable.up },
		down = {
			reliable = {
				send = function(run: () -> ())
					if not world.post(serverPlayer, run) then
						lanes.down.send(run)
					end
				end,
			},
			unreliable = unreliable.down,
		},
		toServer = function(o: Instance): Instance?
			return mirrored().toServer(o)
		end,
		toClient = function(o: Instance): Instance?
			return mirrored().toClient(o)
		end,
		receivedByServer = function(o: Instance): Instance?
			return mirrored().receivedByServer(o)
		end,
		receivedByClient = function(o: Instance): Instance?
			return mirrored().receivedByClient(o)
		end,
		retired = function(o: Instance): boolean
			return mirrored().retired(o)
		end,
	}
	local methods = remotes.clientMethods(clientLink)
	methods.Player = {
		LoadCharacterAsync = serverOnly("Player", "LoadCharacterAsync"),
		LoadCharacter = serverOnly("Player", "LoadCharacter"),
		Kick = function(plr: Instance)
			if mirrored().toServer(plr) ~= serverPlayer then
				error("Cannot kick a non-local Player from a LocalScript", 0)
			end
			world.depart(actor)
		end,
	}
	for service, names in SERVER_SERVICES do
		local t: { [string]: unknown } = {}
		for _, name in names do
			t[name] = serverOnly(service, name)
		end
		methods[service] = t
	end
	methods.DataModel = {
		IsLoaded = function(): boolean
			return seated().phase == "loaded"
		end,
		BindToClose = serverOnly("DataModel", "BindToClose"),
	}
	for _, name in MSG_METHODS do
		env.fake("MessagingService." .. name, serverOnly("MessagingService", name))
	end
	for _, name in OWNER_METHODS do
		env.fake("BasePart." .. name, ownerServerOnly)
	end

	local sources: { [Instance]: string } = {}
	setmetatable(sources, WEAK_K)
	local runtime = PlaceRuntime.create(eng, { root = eng.game, scripts = {}, sources = sources }, {
		aliases = cfg.aliases,
		cache = deps.cache,
		host = deps.host,
		client = { name = subject.name, userId = subject.userId, viewport = viewport },
		beforeRender = if cfg.layoutEachFrame == false then nil else layout.step,
	}, {
		role = "client",
		ordinal = ordinal,
		startedAt = group.clock(),
		random = Generator.generator(Generator.derive(seed, label)),
		methods = methods,
		refuse = refuse,
	})
	placed = runtime
	if subject.device then
		DeviceProfiles.apply(eng, subject.device)
	end

	local players = eng.service "Players"
	local player, playerGui = makePlayer(eng, subject, { "PlayerScripts" })
	env.poke(players, "LocalPlayer", player)
	runtime.localPlayer, player.Parent, interface = player, players, playerGui
	if cfg.engineProvidedInput then
		PlaceBoot.mountCharacterInput(eng, player)
	end

	local spawned = false
	local mirror = Replication.mirror(
		{ engine = server, sources = world.sources, refuse = world.server.refuse },
		{ engine = eng, sources = sources, refuse = refuse },
		{
			created = function(obj: Instance)
				if obj.ClassName == "Player" then
					env.fire(players, "PlayerAdded", obj)
				end
			end,
			property = function(obj: Instance, name: string, value: unknown): boolean
				if name == "Character" and obj.ClassName == "Player" then
					if obj.Character ~= nil then
						env.fire(obj, "CharacterRemoving", obj.Character)
					end
					env.poke(obj, "Character", value)
					if value == nil then
						return true
					end
					if obj == player then
						if spawned and eng.service("StarterGui").ResetPlayerGuiOnSpawn ~= false then
							Characters.clearInterface(playerGui, function(child: Instance): boolean
								return mirrored().toServer(child) ~= nil
							end)
						end
						spawned = true
					end
					env.fire(obj, "CharacterAdded", value)
					if obj == player then
						local s = seated()
						s.runner.open {}
						if s.phase == "loaded" and s.stage ~= "character" then
							world.reach(s, "character")
						end
					end
					return true
				elseif name == "Playing" and obj.ClassName == "Sound" then
					env.method(obj, if value == true then "Play" else "Stop")(obj)
					return true
				end
				return false
			end,
			removing = function(obj: Instance)
				if obj.ClassName == "Player" then
					env.fire(players, "PlayerRemoving", obj)
				end
			end,
			owns = function(obj: Instance): "client" | "other" | "automatic"
				if not obj:IsDescendantOf(workspace) then
					return "other"
				end
				local owner = ownership.ownerOf(obj)
				return if owner == "automatic" then "automatic" elseif owner == serverPlayer then "client" else "other"
			end,
			destroyedAt = world.destroyedAt,
			carries = function(obj: Instance): boolean
				return ownership.carriedBy(obj) == serverPlayer
			end,
			push = function(obj: Instance, name: string, value: unknown, stamp: number)
				local s = seated()
				local vals = s.values[obj]
				if vals == nil then
					vals = {}
					s.values[obj] = vals
				end
				if vals[name] == nil then
					s.pushed[#s.pushed + 1] = { object = obj, member = name }
				end
				vals[name] = { value = value, stamp = stamp }
			end,
		}
	)
	bound.mirror = mirror
	mirror.pair(serverPlayer, player)
	mirror.pair(serverGui, playerGui)

	local health = Characters.watchHealth(eng, function() end)
	local scriptsRunner = Scripts.create {
		engine = eng,
		runtime = runtime,
		role = "client",
		player = function(): Instance?
			return player
		end,
		sources = sources,
	}
	local input = InputHost.simulated(env, {
		playerGui = playerGui,
		inputService = eng.service "UserInputService",
		layout = layout,
		inset = function()
			local inset = runtime.device().guiInset
			return { X = inset[1], Y = inset[2] }
		end,
		library = eng.datatypes,
		activationWindowSeconds = 0.5,
		read = if bridge.ui then bridge.ui.styled else nil,
	})
	local camera = assert(eng.service("Workspace"):FindFirstChildOfClass "Camera")
	if cfg.engineProvidedInput then
		env.poke(camera, "CameraType", eng.datatypes.Enum.CameraType.Custom)
	end
	local client: Client = {
		actor = actor,
		subject = subject,
		engine = eng,
		runtime = runtime,
		bridge = bridge,
		run = world.runner(eng, actor, function(): boolean
			return seated().connected
		end),
		scripts = scriptsRunner.names,
		player = player,
		playerGui = playerGui,
		camera = camera,
		serverPlayer = serverPlayer,
		input = input,
		device = input.device(),
		stage = function(): Stage
			return seated().stage
		end,
		network = function()
			return {
				dropped = unreliable.up.dropped() + unreliable.down.dropped(),
				discarded = remotes.discarded(clientLink),
			}
		end,
	}
	local seat: Seat = {
		link = clientLink,
		client = client,
		mirror = mirror,
		runtime = runtime,
		runner = scriptsRunner,
		lanes = { arriving = { lanes.up, lanes.reliable, unreliable.up }, leaving = { lanes.down, unreliable.down } },
		state = lanes,
		phase = "waiting",
		stage = "server",
		connected = true,
		snapshots = 0,
		pushed = {},
		values = {},
		close = function()
			for _, lane in { lanes.up, lanes.reliable, lanes.down, unreliable.up, unreliable.down } do
				lane.close()
			end
			mirror.close()
			scriptsRunner.close()
			health:Disconnect()
			input.close()
			for index = #runtime.closeHandlers, 1, -1 do
				runtime.closeHandlers[index]()
			end
			bridge.close()
			group.close(member)
		end,
	}
	bound.seat = seat
	return seat
end

return { create = create }
