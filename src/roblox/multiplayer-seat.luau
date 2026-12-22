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
local SERVER_SERVICES: { [string]: { string } } = {
	DataStoreService = { "GetDataStore", "GetOrderedDataStore", "GetGlobalDataStore" },
	MemoryStoreService = { "GetHashMap" },
}

local function serverService(service: string, method: string): (Instance) -> never
	return function(_object: Instance): never
		error(("%s:%s can only be called from the server"):format(service, method), 0)
	end
end

local function create<B>(world: World<B>, visit: Visit): Seat
	local subject, actor, ordinal = visit.subject, visit.actor, visit.ordinal
	local config, deps, seed = world.config, world.deps, world.seed
	local group, courier, remotes, ownership = world.group, world.courier, world.remotes, world.ownership
	local server = world.server.engine
	local serverEnvironment, workspace = server.environment, server.service "Workspace"
	local profile = if subject.device then DeviceProfiles.get(subject.device) else nil
	assert(profile == nil or subject.viewport == nil, "choose a client device or a viewport, not both")
	local viewport = if profile then { x = profile.width, y = profile.height } else subject.viewport or DEFAULT_VIEWPORT

	local placed: Types.SeatRuntime? = nil
	local interface: Instance? = nil
	local bridge, member = world.newBridge(actor, {
		roots = function(): { Instance }
			return if interface then { interface } else {}
		end,
		viewport = function()
			local size = assert(placed).device().viewport
			return { X = size[1], Y = size[2] }
		end,
		screenArea = function(screen: Instance)
			return assert(placed).screenArea(screen)
		end,
	})
	local engine = bridge.placeEngine()
	local environment: Environment.Environment = engine.environment
	world.identify(engine)
	local layout = assert(bridge.layout, "newBridge must pass options.layout to the bridge of a client")
	local label = actor .. ":" .. tostring(visit.visit)
	local chosen: Network = subject.network or config.network or {}
	local network: Network = table.clone(chosen)
	network.seed = network.seed or seed

	local serverPlayer = server.newInstance("Player", true)
	serverEnvironment.poke(serverPlayer, "Name", subject.name)
	serverEnvironment.poke(serverPlayer, "DisplayName", subject.name)
	serverEnvironment.poke(serverPlayer, "UserId", subject.userId)
	local serverGui = PlaceBoot.named(server, "PlayerGui", "PlayerGui", serverPlayer)
	PlaceBoot.named(server, "Backpack", "Backpack", serverPlayer)
	PlaceBoot.named(server, "StarterGear", "StarterGear", serverPlayer)
	if subject.joinData then
		TeleportFakes.setJoinData(serverEnvironment, serverPlayer, subject.joinData)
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
		engine = engine,
		tag = { source = "network" },
		refuse = refuse,
		player = serverPlayer,
		up = {
			reliable = lanes.reliable,
			unreliable = unreliable.up,
		},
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
		toServer = function(object: Instance): Instance?
			return mirrored().toServer(object)
		end,
		toClient = function(object: Instance): Instance?
			return mirrored().toClient(object)
		end,
		receivedByServer = function(object: Instance): Instance?
			return mirrored().receivedByServer(object)
		end,
		receivedByClient = function(object: Instance): Instance?
			return mirrored().receivedByClient(object)
		end,
		retired = function(object: Instance): boolean
			return mirrored().retired(object)
		end,
	}
	local methods = remotes.clientMethods(clientLink)
	methods.Player = {
		LoadCharacterAsync = serverService("Player", "LoadCharacterAsync"),
		LoadCharacter = serverService("Player", "LoadCharacter"),
		Kick = function(player: Instance)
			if mirrored().toServer(player) ~= serverPlayer then
				error("Cannot kick a non-local Player from a LocalScript", 0)
			end
			world.depart(actor)
		end,
	}
	for service, names in SERVER_SERVICES do
		methods[service] = {}
		for _, name in names do
			methods[service][name] = serverService(service, name)
		end
	end
	methods.DataModel = {
		IsLoaded = function(): boolean
			return seated().phase == "loaded"
		end,
		BindToClose = serverService("DataModel", "BindToClose"),
	}
	for _, name in { "PublishAsync", "SubscribeAsync" } do
		environment.fake("MessagingService." .. name, serverService("MessagingService", name))
	end
	for _, name in { "SetNetworkOwner", "SetNetworkOwnershipAuto", "GetNetworkOwner" } do
		environment.fake("BasePart." .. name, function(): never
			error("Network Ownership API can only be called from the Server", 0)
		end)
	end

	local sources: { [Instance]: string } = {}
	setmetatable(sources, { __mode = "ks" })
	local runtime = PlaceRuntime.create(engine, { root = engine.game, scripts = {}, sources = sources }, {
		aliases = config.aliases,
		cache = deps.cache,
		host = deps.host,
		client = {
			name = subject.name,
			userId = subject.userId,
			viewport = viewport,
		},
		beforeRender = if config.layoutEachFrame == false
			then nil
			else function()
				layout.step()
			end,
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
		DeviceProfiles.apply(engine, subject.device)
	end

	local players = engine.service "Players"
	local player = engine.newInstance("Player", true)
	environment.poke(player, "Name", subject.name)
	environment.poke(player, "DisplayName", subject.name)
	environment.poke(player, "UserId", subject.userId)
	local playerGui = PlaceBoot.named(engine, "PlayerGui", "PlayerGui", player)
	PlaceBoot.named(engine, "PlayerScripts", "PlayerScripts", player)
	environment.poke(players, "LocalPlayer", player)
	runtime.localPlayer = player
	player.Parent = players
	interface = playerGui
	if config.engineProvidedInput then
		PlaceBoot.mountCharacterInput(engine, player)
	end

	local spawned = false
	local function characterChanged(owner: Instance, value: unknown)
		local previous = owner.Character
		if previous ~= nil then
			environment.fire(owner, "CharacterRemoving", previous)
		end
		environment.poke(owner, "Character", value)
		if value == nil then
			return
		end
		if owner == player then
			if spawned and engine.service("StarterGui").ResetPlayerGuiOnSpawn ~= false then
				Characters.clearInterface(playerGui, function(child: Instance): boolean
					return mirrored().toServer(child) ~= nil
				end)
			end
			spawned = true
		end
		environment.fire(owner, "CharacterAdded", value)
		if owner == player then
			local seat = seated()
			seat.runner.open {}
			if seat.phase == "loaded" and seat.stage ~= "character" then
				world.reach(seat, "character")
			end
		end
	end
	local mirror = Replication.mirror(
		{ engine = server, sources = world.sources, refuse = world.server.refuse },
		{ engine = engine, sources = sources, refuse = refuse },
		{
			created = function(object: Instance)
				if object.ClassName == "Player" then
					environment.fire(players, "PlayerAdded", object)
				end
			end,
			property = function(object: Instance, name: string, value: unknown): boolean
				if name == "Character" and object.ClassName == "Player" then
					characterChanged(object, value)
					return true
				elseif name == "Playing" and object.ClassName == "Sound" then
					environment.method(object, if value == true then "Play" else "Stop")(object)
					return true
				end
				return false
			end,
			removing = function(object: Instance)
				if object.ClassName == "Player" then
					environment.fire(players, "PlayerRemoving", object)
				end
			end,
			owns = function(object: Instance): "client" | "other" | "automatic"
				if not object:IsDescendantOf(workspace) then
					return "other"
				end
				local owner = ownership.ownerOf(object)
				return if owner == "automatic" then "automatic" elseif owner == serverPlayer then "client" else "other"
			end,
			destroyedAt = world.destroyedAt,
			carries = function(object: Instance): boolean
				return ownership.carriedBy(object) == serverPlayer
			end,
			push = function(object: Instance, name: string, value: unknown, stamp: number)
				local seat = seated()
				local values = seat.values[object]
				if values == nil then
					values = {}
					seat.values[object] = values
				end
				if values[name] == nil then
					table.insert(seat.pushed, { object = object, member = name })
				end
				values[name] = { value = value, stamp = stamp }
			end,
		}
	)
	bound.mirror = mirror
	mirror.pair(serverPlayer, player)
	mirror.pair(serverGui, playerGui)

	local health = Characters.watchHealth(engine, function() end)
	local scriptsRunner = Scripts.create {
		engine = engine,
		runtime = runtime,
		role = "client",
		player = function(): Instance?
			return player
		end,
		sources = sources,
	}
	local input = InputHost.simulated(environment, {
		playerGui = playerGui,
		inputService = engine.service "UserInputService",
		layout = layout,
		inset = function()
			local inset = runtime.device().guiInset
			return { X = inset[1], Y = inset[2] }
		end,
		library = engine.datatypes,
		activationWindowSeconds = 0.5,
		read = if bridge.ui then bridge.ui.styled else nil,
	})
	local camera = assert(engine.service("Workspace"):FindFirstChildOfClass "Camera")
	if config.engineProvidedInput then
		environment.poke(camera, "CameraType", engine.datatypes.Enum.CameraType.Custom)
	end
	local client: Client = {
		actor = actor,
		subject = subject,
		engine = engine,
		runtime = runtime,
		bridge = bridge,
		run = world.runner(engine, actor, function(): boolean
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
