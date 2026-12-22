--!strict

local Cases = require "./multiplayer-cases"
local Characters = require "./multiplayer-characters"
local Core = require "../core"
local Courier = require "./multiplayer-courier"
local DeviceCatalog = require "./device-catalog"
local DeviceProfiles = require "./device-profiles"
local Environment = require "./environment"
local FixtureBridge = require "./fixture-bridge"
local Generator = require "../core/random"
local InputHost = require "./input-host"
local Native = require "./experience-host"
local Ownership = require "./multiplayer-ownership"
local PlaceBoot = require "./place-boot"
local PlaceRuntime = require "./place-runtime"
local ReflectionSnapshot = require "./reflection-snapshot"
local Remotes = require "./multiplayer-remotes"
local Replication = require "./multiplayer-replication"
local Scheduler = require "./scheduler"
local Scripts = require "./multiplayer-scripts"
local TeleportFakes = require "./teleport-fakes"
local Types = require "./place-types"
local UiLayout = require "./ui-layout"

type Instance = Types.Instance
export type Stage = "server" | "player" | "client" | "character" | "disconnected"
export type Transition = "respawn" | "disconnect" | "rejoin"
export type Network = Courier.Network
export type Subject = {
	name: string,
	userId: number,
	device: string?,
	viewport: { x: number, y: number }?,
	displaySize: DeviceCatalog.DisplaySize?,
	network: Network?,
	joinData: { [string]: unknown }?,
}
export type View = { actor: string, engine: Types.Engine, runtime: Types.Runtime, player: Instance? }
export type Config = {
	projectPath: string,
	identity: PlaceBoot.Identity,
	jobId: string?,
	aliases: { [string]: string },
	engineProvidedInput: boolean,
	clients: { Subject }?,
	network: Network?,
	seed: number?,
	frameSeconds: number?,
	serverFrames: number?,
	settleSeconds: number?,
	layoutEachFrame: boolean?,
	streaming: "everything"?,
	opaque: PlaceBoot.Opaque?,
	observe: ((stage: Stage, view: View) -> ())?,
}
export type BridgeOptions = ReflectionSnapshot.Options
export type Deps<B = unknown> = {
	newBridge: (options: BridgeOptions, actor: string) -> FixtureBridge.Bridge,
	cache: PlaceBoot.Cache<B>,
	host: PlaceBoot.Host<B>,
	files: PlaceBoot.Files,
}
export type Run = (body: () -> ...unknown, seconds: number?) -> ...unknown
export type Actor = {
	actor: string,
	engine: Types.Engine,
	runtime: Types.Runtime,
	bridge: FixtureBridge.Bridge,
	run: Run,
	scripts: () -> { string },
}
export type Client = Actor & {
	subject: Subject,
	player: Instance,
	playerGui: Instance,
	camera: Instance,
	serverPlayer: Instance,
	input: InputHost.Simulated,
	device: InputHost.Device,
	stage: () -> Stage,
	network: () -> { dropped: number, discarded: number },
}
export type Diagnostic = { actor: string, kind: string, text: string, source: string }
export type HostOptions = {
	server: Native.Registry?,
	client: ((client: Client) -> Native.Registry)?,
	capabilities: { string }?,
	capture: ((actor: string, checkpoint: string) -> { Core.Artifact })?,
}
export type Place = {
	server: Actor,
	clients: () -> { Client },
	client: (actor: string) -> Client,
	join: (subject: Subject) -> Client,
	disconnect: (actor: string) -> (),
	rejoin: (actor: string, subject: Subject?) -> Client,
	respawn: (actor: string) -> (),
	lifecycle: (actor: string, transition: Transition) -> (),
	settle: (seconds: number?) -> (),
	step: (seconds: number?) -> (),
	sleep: (seconds: number) -> (),
	now: () -> number,
	diagnostics: () -> { Diagnostic },
	lines: () -> { string },
	host: (options: HostOptions?) -> Core.CaseHost,
	close: () -> (),
}

local EXECUTOR = "simulated-multiplayer"
local MAX_CLIENTS = 64
local DRAIN_ROUNDS = 64
local SERVER_FRAMES = 4
local SETTLE_SECONDS = 10
local RUN_SECONDS = 10
local CLOSE_SECONDS = 30
local DEFAULT_VIEWPORT = { x = 1280, y = 720 }
local FIRST_CONTAINERS = { "ReplicatedFirst" }
local CLIENT_CONTAINERS = { "PlayerScripts", "ReplicatedStorage", "Workspace", "PlayerGui", "Backpack", "Character" }
local SERVER_CONTAINERS =
	{ "ServerScriptService", "Workspace", "ReplicatedStorage", "ReplicatedFirst", "ServerStorage", "Backpack" }
local SERVER_SERVICES: { [string]: { string } } = {
	DataStoreService = { "GetDataStore", "GetOrderedDataStore", "GetGlobalDataStore" },
	MemoryStoreService = { "GetHashMap" },
}

type Push = { value: unknown, stamp: number }
type Phase = "waiting" | "first" | "loaded"
type Seat = {
	link: Remotes.Link,
	client: Client,
	mirror: Replication.Mirror,
	runtime: Types.SeatRuntime,
	runner: Scripts.Runner,
	state: { up: Courier.Lane, down: Courier.Lane },
	phase: Phase,
	stage: Stage,
	connected: boolean,
	snapshots: number,
	pushed: { { object: Instance, member: string } },
	values: { [Instance]: { [string]: Push } },
	close: () -> (),
}

local function serverService(service: string, method: string): (Instance) -> never
	return function(_object: Instance): never
		error(("%s:%s can only be called from the server"):format(service, method), 0)
	end
end

local function boot<B>(config: Config, deps: Deps<B>): Place
	local frameSeconds = config.frameSeconds or PlaceBoot.FRAME_SECONDS
	assert(frameSeconds > 0 and frameSeconds < math.huge, "frame duration must be positive and finite")
	local settleSeconds = config.settleSeconds or SETTLE_SECONDS
	local seed = config.seed or 0
	local group = Scheduler.group()
	local courier = Courier.create(group.clock)
	local refused: { string } = {}
	local closed = false
	local stepping, closing = false, false
	local seats: { Seat } = {}
	local history: { { actor: string, engine: Types.Engine } } = {}
	local departures: { string } = {}
	local actors: { [string]: { subject: Subject, visits: number, ordinal: number } } = {}
	local joined = 0

	local function refuser(actor: string): (string) -> never
		return function(message: string): never
			local text = actor .. ": " .. message
			table.insert(refused, text)
			error(message, 0)
		end
	end

	local function newBridge(actor: string, layout: UiLayout.Options?): (FixtureBridge.Bridge, Scheduler.Scheduler)
		local member = group.member()
		local bridge = deps.newBridge({ scheduler = member, layout = layout }, actor)
		assert(
			bridge.environment.scheduler == member,
			"newBridge must pass options.scheduler to the bridge that it creates"
		)
		return bridge, member
	end

	local function identify(engine: Types.Engine)
		local environment, game = engine.environment, engine.game
		environment.poke(game, "GameId", config.identity.universeId)
		environment.poke(game, "PlaceId", config.identity.placeId)
		environment.poke(game, "PlaceVersion", config.identity.placeVersion)
		environment.poke(game, "JobId", config.jobId or "simulated-multiplayer-place")
	end

	local function observe(stage: Stage, actor: Actor, player: Instance?)
		if config.observe then
			config.observe(
				stage,
				{ actor = actor.actor, engine = actor.engine, runtime = actor.runtime, player = player }
			)
		end
	end

	local step: (number?) -> ()
	local function runner(engine: Types.Engine, actor: string, alive: () -> boolean): Run
		local tag = { source = "test" }
		return function(body: () -> ...unknown, seconds: number?): ...unknown
			if closed or not alive() then
				error("actor unavailable: " .. actor, 0)
			end
			local limit = seconds or RUN_SECONDS
			assert(limit > 0 and limit < math.huge, "run needs a finite positive time limit")
			local results: { n: number, [number]: unknown }? = nil
			engine.environment.scheduler.spawnTagged(tag, function()
				results = table.pack(pcall(body))
			end)
			local deadline = group.clock() + limit
			while results == nil do
				assert(not stepping, "run cannot wait inside a frame")
				assert(alive(), "actor disconnected: " .. actor)
				assert(group.clock() < deadline, ("%s did not finish within %g simulated seconds"):format(actor, limit))
				step()
			end
			local finished = assert(results)
			if finished[1] ~= true then
				error(finished[2], 0)
			end
			return table.unpack(finished, 2, finished.n)
		end
	end

	local function seatOf(actor: string): Seat
		for _, seat in seats do
			if seat.link.actor == actor then
				return seat
			end
		end
		error("actor unavailable: " .. tostring(actor), 0)
	end

	local serverBridge = newBridge("server", nil)
	local server = serverBridge.placeEngine()
	local serverEnvironment = server.environment
	local mounted = PlaceBoot.buildTree(server, config.projectPath, {
		cache = deps.cache,
		host = deps.host,
		files = deps.files,
		opaque = config.opaque,
	})
	setmetatable(mounted.sources, { __mode = "ks" })
	local workspace = server.service "Workspace"
	assert(
		serverEnvironment.propertyOf(workspace, "StreamingEnabled") ~= true or config.streaming == "everything",
		'unsupported_replication: Workspace.StreamingEnabled is on and streaming is not modelled; set streaming = "everything" to replicate every instance to every client'
	)
	identify(server)
	PlaceBoot.mountTextChat(server)
	PlaceBoot.named(server, "Camera", "Camera", workspace)
	serverEnvironment.poke(workspace, "CurrentCamera", workspace:FindFirstChildOfClass "Camera")
	local terrain = workspace:FindFirstChildOfClass "Terrain"
		or PlaceBoot.named(server, "Terrain", "Terrain", workspace)
	serverEnvironment.poke(workspace, "Terrain", terrain)
	local starterPlayer = server.service "StarterPlayer"
	for _, name in { "StarterPlayerScripts", "StarterCharacterScripts" } do
		if starterPlayer:FindFirstChildOfClass(name) == nil then
			PlaceBoot.named(server, name, name, starterPlayer)
		end
	end

	local serverSide: Remotes.Side =
		{ actor = "server", engine = server, tag = { source = "network" }, refuse = refuser "server" }
	local function links(): { Remotes.Link }
		local found: { Remotes.Link } = {}
		for _, seat in seats do
			table.insert(found, seat.link)
		end
		return found
	end
	local tracker = Replication.track { engine = server, sources = mounted.sources, refuse = serverSide.refuse }
	local remotes = Remotes.create { server = serverSide, links = links, visible = tracker.visible }
	local ownership = Ownership.create(server)
	local characters = Characters.create {
		engine = server,
		mayRespawn = function(player: Instance): boolean
			for _, seat in seats do
				if seat.link.player == player then
					return true
				end
			end
			return false
		end,
		dressed = tracker.postpone,
	}
	local function spawnCharacter(player: Instance)
		characters.spawn(player)
	end
	local function depart(player: Instance)
		for _, seat in seats do
			if seat.link.player == player then
				table.insert(departures, seat.link.actor)
			end
		end
	end
	local shutdown: { () -> () } = {}
	local serverMethods = remotes.serverMethods()
	serverMethods.DataModel = {
		BindToClose = function(_game: Instance, callback: () -> ())
			assert(type(callback) == "function", "BindToClose needs a function")
			table.insert(shutdown, callback)
		end,
	}
	serverMethods.Player = {
		LoadCharacterAsync = spawnCharacter,
		LoadCharacter = spawnCharacter,
		Kick = depart,
	}
	local serverRuntime = PlaceRuntime.create(server, mounted, {
		aliases = config.aliases,
		cache = deps.cache,
		host = deps.host,
	}, {
		role = "server",
		ordinal = 0,
		startedAt = 0,
		random = Generator.generator(Generator.derive(seed, "server")),
		methods = serverMethods,
	})
	local serverRunner = Scripts.create {
		engine = server,
		runtime = serverRuntime,
		role = "server",
		player = function(): Instance?
			return nil
		end,
		sources = mounted.sources,
	}
	local serverActor: Actor = {
		actor = "server",
		engine = server,
		runtime = serverRuntime,
		bridge = serverBridge,
		run = runner(server, "server", function(): boolean
			return true
		end),
		scripts = serverRunner.names,
	}
	table.insert(history, { actor = "server", engine = server })

	local function reach(seat: Seat, stage: Stage)
		seat.stage = stage
		observe(stage, seat.client, seat.client.player)
	end

	local function advance(seat: Seat)
		if seat.phase == "first" then
			seat.runner.open(FIRST_CONTAINERS)
			reach(seat, "player")
		elseif seat.phase == "loaded" then
			local engine = seat.client.engine
			local scripts = engine.service("StarterPlayer"):FindFirstChild "StarterPlayerScripts"
			local playerScripts = assert(engine.environment.childWhichIsA(seat.client.player, "PlayerScripts"))
			if scripts then
				for _, child in scripts:GetChildren() do
					local copy = child:Clone()
					if copy then
						copy.Parent = playerScripts
					end
				end
			end
			engine.environment.fire(engine.game, "Loaded")
			seat.runner.open(CLIENT_CONTAINERS)
			reach(seat, "client")
			seat.link.up.reliable.send(function()
				if characters.autoLoads() and seat.link.player.Character == nil then
					characters.spawn(seat.link.player)
				end
			end)
		end
	end

	local function arrive(seat: Seat, batch: () -> (), phase: Phase)
		seat.state.down.send(function()
			batch()
			seat.phase = phase
			advance(seat)
		end)
	end

	local function transmit()
		tracker.flush()
		for _, seat in seats do
			if seat.phase == "waiting" and seat.snapshots == 0 then
				local batch = tracker.snapshot(seat.link.player, "first")
				seat.snapshots += 1
				arrive(seat, function()
					seat.mirror.apply(batch)
				end, "first")
				tracker.attach {
					player = seat.link.player,
					loaded = false,
					send = function(changes)
						seat.state.down.send(function()
							seat.mirror.apply(changes)
						end)
					end,
				}
			elseif seat.phase == "first" and seat.snapshots == 1 then
				local batch = tracker.snapshot(seat.link.player, "rest")
				seat.snapshots += 1
				arrive(seat, function()
					seat.mirror.apply(batch)
				end, "loaded")
				tracker.loaded(seat.link.player)
			end
			local pushed, values = seat.pushed, seat.values
			seat.pushed, seat.values = {}, {}
			for _, entry in pushed do
				local push = values[entry.object][entry.member]
				seat.state.up.send(function()
					if not serverEnvironment.isAlive(entry.object) then
						return
					elseif ownership.ownerOf(entry.object) == seat.link.player then
						tracker.relay(entry.object, entry.member, push.value, seat.link.player, push.stamp)
					else
						tracker.resend(entry.object, entry.member)
					end
				end)
			end
		end
	end

	local function leave(actor: string)
		local seat = seatOf(actor)
		local player = seat.link.player
		local environment = serverEnvironment
		environment.fire(server.service "Players", "PlayerRemoving", player)
		seat.connected = false
		seat.stage = "disconnected"
		table.remove(seats, assert(table.find(seats, seat)))
		remotes.disconnect(seat.link)
		tracker.detach(player)
		local character = player.Character
		if character ~= nil then
			environment.assertInstance(character):Destroy()
		end
		player:Destroy()
		seat.close()
		observe("disconnected", seat.client, nil)
	end

	local function raise()
		if #refused > 0 then
			local text = table.concat(refused, "\n")
			table.clear(refused)
			error(text, 0)
		end
	end

	function step(seconds: number?)
		assert(not closed, "the multiplayer place is closed")
		assert(not stepping, "step cannot run inside a frame")
		local duration = seconds or frameSeconds
		assert(duration >= 0 and duration < math.huge, "frame duration must be finite and nonnegative")
		stepping = true
		local ok, failure = pcall(function(): nil
			group.advance(duration)
			courier.advance()
			group.drain(DRAIN_ROUNDS)
			local arriving: { Courier.Lane } = {}
			for _, seat in seats do
				table.insert(arriving, seat.state.up)
				table.insert(arriving, seat.link.up.reliable)
				table.insert(arriving, seat.link.up.unreliable)
			end
			courier.deliver(arriving)
			remotes.flush(serverSide)
			group.drain(DRAIN_ROUNDS)
			serverRuntime.frame(duration)
			group.drain(DRAIN_ROUNDS)
			for _, seat in table.clone(seats) do
				courier.deliver { seat.state.down, seat.link.down.reliable, seat.link.down.unreliable }
				remotes.flush(seat.link)
				group.drain(DRAIN_ROUNDS)
				seat.runtime.frame(duration)
				group.drain(DRAIN_ROUNDS)
			end
			transmit()
			local leaving = departures
			departures = {}
			for _, actor in leaving do
				for _, seat in table.clone(seats) do
					if seat.link.actor == actor then
						leave(actor)
					end
				end
			end
			return nil
		end)
		stepping = false
		raise()
		if not ok then
			error(failure, 0)
		end
	end

	local function connect(subject: Subject, actor: string, ordinal: number, visit: number): Client
		assert(subject.name ~= "", "a client needs a name")
		assert(subject.userId % 1 == 0, "a client userId must be a whole number")
		assert(#seats < MAX_CLIENTS, ("a multiplayer place holds at most %d clients"):format(MAX_CLIENTS))
		for _, seat in seats do
			assert(
				seat.client.subject.userId ~= subject.userId,
				("userId %d is already connected"):format(subject.userId)
			)
		end
		local profile = if subject.device then DeviceProfiles.get(subject.device) else nil
		assert(profile == nil or subject.viewport == nil, "choose a client device or a viewport, not both")
		local viewport = if profile
			then { x = profile.width, y = profile.height }
			else subject.viewport or DEFAULT_VIEWPORT

		local placed: Types.SeatRuntime? = nil
		local interface: Instance? = nil
		local bridge, member = newBridge(actor, {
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
		identify(engine)
		local layout = assert(bridge.layout, "newBridge must pass options.layout to the bridge of a client")
		local label = actor .. ":" .. tostring(visit)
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
		local refuse = refuser(actor)
		local clientLink: Remotes.Link = {
			actor = actor,
			engine = engine,
			tag = { source = "network" },
			refuse = refuse,
			player = serverPlayer,
			up = {
				reliable = courier.lane(label .. ":up:reliable", "reliable", network),
				unreliable = courier.lane(label .. ":up:unreliable", "unreliable", network),
			},
			down = {
				reliable = courier.lane(label .. ":down:reliable", "reliable", network),
				unreliable = courier.lane(label .. ":down:unreliable", "unreliable", network),
			},
			toServer = function(object: Instance): Instance?
				return mirrored().toServer(object)
			end,
			toClient = function(object: Instance): Instance?
				return mirrored().toClient(object)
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
				table.insert(departures, actor)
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
				displaySize = subject.displaySize,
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
					reach(seat, "character")
				end
			end
		end
		local mirror = Replication.mirror(
			{ engine = server, sources = mounted.sources, refuse = serverSide.refuse },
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
					local owner = ownership.ownerOf(object)
					return if owner == "automatic"
						then "automatic"
						elseif owner == serverPlayer then "client"
						else "other"
				end,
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
		local lanes = {
			up = courier.lane(label .. ":up:state", "state", network),
			down = courier.lane(label .. ":down:state", "state", network),
		}
		local client: Client = {
			actor = actor,
			subject = subject,
			engine = engine,
			runtime = runtime,
			bridge = bridge,
			run = runner(engine, actor, function(): boolean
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
					dropped = clientLink.up.unreliable.dropped() + clientLink.down.unreliable.dropped(),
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
			state = lanes,
			phase = "waiting",
			stage = "server",
			connected = true,
			snapshots = 0,
			pushed = {},
			values = {},
			close = function()
				for _, lane in { lanes.up, lanes.down, clientLink.up.reliable, clientLink.up.unreliable } do
					lane.close()
				end
				clientLink.down.reliable.close()
				clientLink.down.unreliable.close()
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
		table.insert(seats, seat)
		table.insert(history, { actor = actor, engine = engine })
		local serverPlayers = server.service "Players"
		serverPlayer.Parent = serverPlayers
		serverEnvironment.fire(serverPlayers, "PlayerAdded", serverPlayer)
		return client
	end

	local function join(subject: Subject): Client
		assert(not closed, "the multiplayer place is closed")
		joined += 1
		local actor = "client-" .. tostring(joined)
		local ok, result = pcall(connect, subject, actor, joined, 1)
		if not ok then
			joined -= 1
			error(result, 0)
		end
		actors[actor] = { subject = subject, visits = 1, ordinal = joined }
		return result
	end

	local function rejoin(actor: string, subject: Subject?): Client
		assert(not closed, "the multiplayer place is closed")
		local known = actors[actor]
		assert(known, "unknown actor: " .. tostring(actor))
		for _, seat in seats do
			assert(seat.link.actor ~= actor, actor .. " is already connected")
		end
		local returning = subject or known.subject
		assert(returning.userId == known.subject.userId, actor .. " must rejoin with the same userId")
		known.visits += 1
		known.subject = returning
		return connect(returning, actor, known.ordinal, known.visits)
	end

	local function disconnect(actor: string)
		assert(not stepping, "disconnect cannot run inside a frame; call Player:Kick there")
		leave(actor)
		raise()
	end

	local function respawn(actor: string)
		characters.spawn(seatOf(actor).link.player)
	end

	local function ready(seat: Seat): boolean
		local expected = seat.link.player.Character
		if expected ~= nil and tracker.visible(serverEnvironment.assertInstance(expected), seat.link.player) then
			local copy = seat.mirror.toClient(serverEnvironment.assertInstance(expected))
			return seat.stage == "character" and copy ~= nil and seat.client.player.Character == copy
		end
		return seat.stage == "character" or seat.stage == "client" and not characters.autoLoads()
	end

	local function settle(seconds: number?)
		local limit = seconds or settleSeconds
		local deadline = group.clock() + limit
		while true do
			local waiting: { string } = {}
			for _, seat in seats do
				if not ready(seat) then
					table.insert(waiting, seat.link.actor .. " at stage " .. seat.stage)
				end
			end
			if #waiting == 0 then
				return
			end
			if group.clock() >= deadline then
				error(
					("clients did not settle within %g simulated seconds: %s"):format(
						limit,
						table.concat(waiting, ", ")
					),
					0
				)
			end
			step()
		end
	end

	local function sleep(seconds: number)
		assert(seconds >= 0 and seconds < math.huge, "sleep needs a finite nonnegative duration")
		local deadline = group.clock() + seconds
		repeat
			step(math.min(frameSeconds, math.max(deadline - group.clock(), 0)))
		until group.clock() >= deadline - 1e-9
	end

	local function bid(): string?
		if serverEnvironment.scheduler.halted() then
			return nil
		end
		local callbacks = shutdown
		shutdown = {}
		local pending = #callbacks
		for _, callback in callbacks do
			serverEnvironment.scheduler.spawnTagged({ source = "BindToClose" }, function()
				local ok, failure = pcall(function(): nil
					callback()
					return nil
				end)
				pending -= 1
				if not ok then
					error(failure, 0)
				end
			end)
		end
		local deadline = group.clock() + CLOSE_SECONDS
		while pending > 0 and group.clock() < deadline do
			local ok, failure = pcall(function(): nil
				step()
				return nil
			end)
			if not ok then
				return tostring(failure)
			end
		end
		return if pending > 0
			then ("%d BindToClose callback(s) did not finish within %d simulated seconds"):format(
				pending,
				CLOSE_SECONDS
			)
			else nil
	end

	local function close()
		if closed or closing then
			return
		end
		assert(not stepping, "close cannot run inside a frame")
		closing = true
		local unfinished = bid()
		for _, seat in table.clone(seats) do
			seat.connected = false
			seat.close()
		end
		closed = true
		table.clear(seats)
		characters.close()
		serverRunner.close()
		ownership.close()
		tracker.close()
		for index = #serverRuntime.closeHandlers, 1, -1 do
			serverRuntime.closeHandlers[index]()
		end
		serverBridge.close()
		if unfinished then
			error(unfinished, 0)
		end
	end

	local function diagnostics(): { Diagnostic }
		local found: { Diagnostic } = {}
		for _, entry in history do
			for _, item in entry.engine.diagnostics do
				table.insert(found, { actor = entry.actor, kind = item.kind, text = item.text, source = item.source })
			end
		end
		return found
	end

	local function host(options: HostOptions?): Core.CaseHost
		local clients: { Cases.Actor } = {}
		for _, seat in seats do
			table.insert(clients, seat.client)
		end
		local settings: HostOptions = options or {}
		return Cases.host {
			executor = EXECUTOR,
			environment = { host = "simulator", clients = tostring(#seats), seed = tostring(seed) },
			server = serverActor,
			clients = clients,
			registryOf = function(actor: Cases.Actor): Native.Registry?
				if actor == serverActor then
					return settings.server
				end
				return if settings.client then settings.client(seatOf(actor.actor).client) else nil
			end,
			resolve = function(actor: string): Cases.Actor
				return if actor == "server" then serverActor else seatOf(actor).client
			end,
			capabilities = settings.capabilities or {},
			capture = settings.capture,
			now = group.clock,
			sleep = sleep,
			frameSeconds = frameSeconds,
			close = close,
		}
	end

	local booted, problem = pcall(function(): nil
		serverRunner.open(SERVER_CONTAINERS)
		for _ = 1, config.serverFrames or SERVER_FRAMES do
			step()
		end
		observe("server", serverActor, nil)
		local subjects: { Subject } = config.clients or {}
		for _, subject in subjects do
			join(subject)
		end
		settle()
		return nil
	end)
	if not booted then
		pcall(close)
		error(problem, 0)
	end

	return {
		server = serverActor,
		clients = function(): { Client }
			local found: { Client } = {}
			for _, seat in seats do
				table.insert(found, seat.client)
			end
			return found
		end,
		client = function(actor: string): Client
			return seatOf(actor).client
		end,
		join = join,
		disconnect = disconnect,
		rejoin = rejoin,
		respawn = respawn,
		lifecycle = function(actor: string, transition: Transition)
			if transition == "respawn" then
				respawn(actor)
			elseif transition == "disconnect" then
				disconnect(actor)
			else
				assert(transition == "rejoin", "unknown transition")
				rejoin(actor)
			end
		end,
		settle = settle,
		step = step,
		sleep = sleep,
		now = group.clock,
		diagnostics = diagnostics,
		lines = function(): { string }
			local lines: { string } = {}
			for _, entry in diagnostics() do
				if entry.kind == "error" or entry.kind == "warn" then
					local head = string.match(entry.text, "^([^\n]*)") or entry.text
					table.insert(lines, ("%s %s %s: %s"):format(entry.kind, entry.actor, entry.source, head))
				end
			end
			return lines
		end,
		host = host,
		close = close,
	}
end

return { boot = boot, EXECUTOR = EXECUTOR, MAX_CLIENTS = MAX_CLIENTS }
