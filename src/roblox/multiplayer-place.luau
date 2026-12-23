--!strict
local Cases = require "./multiplayer-cases"
local CharacterFakes = require "./character-fakes"
local Characters = require "./multiplayer-characters"
local Core = require "../core"
local Courier = require "./multiplayer-courier"
local FixtureBridge = require "./fixture-bridge"
local Generator = require "../core/random"
local MultiplayerTypes = require "./multiplayer-types"
local Native = require "./experience-host"
local Ownership = require "./multiplayer-ownership"
local PlaceBoot = require "./place-boot"
local PlaceRuntime = require "./place-runtime"
local Remotes = require "./multiplayer-remotes"
local Replication = require "./multiplayer-replication"
local Scheduler = require "./scheduler"
local Scripts = require "./multiplayer-scripts"
local Seats = require "./multiplayer-seat"
local Types = require "./place-types"
local UiLayout = require "./ui-layout"

type Instance = Types.Instance
type Stage = MultiplayerTypes.Stage
type Seat = MultiplayerTypes.Seat
type Phase = MultiplayerTypes.Phase
type Run = MultiplayerTypes.Run
type Diagnostic = MultiplayerTypes.Diagnostic
export type Network = MultiplayerTypes.Network
export type Subject = MultiplayerTypes.Subject
export type Config = MultiplayerTypes.Config
export type Deps<B = unknown> = MultiplayerTypes.Deps<B>
export type Actor = MultiplayerTypes.Actor
export type Client = MultiplayerTypes.Client
export type HostOptions = MultiplayerTypes.HostOptions
export type Place = {
	server: Actor,
	clients: () -> { Client },
	client: (actor: string) -> Client,
	join: (subject: Subject) -> Client,
	disconnect: (actor: string) -> (),
	rejoin: (actor: string, subject: Subject?) -> Client,
	respawn: (actor: string) -> (),
	settle: (seconds: number?) -> (),
	step: (seconds: number?) -> (),
	sleep: (seconds: number) -> (),
	now: () -> number,
	diagnostics: () -> { Diagnostic },
	lines: () -> { string },
	host: (options: HostOptions?) -> Core.CaseHost,
	close: () -> (),
}

local EXECUTOR, MAX_CLIENTS, DRAIN_ROUNDS, SERVER_FRAMES = "simulated-multiplayer", 64, 64, 4
local SETTLE_SECONDS, RUN_SECONDS, CLOSE_SECONDS = 10, 10, 30
local FIRST_CONTAINERS = { "ReplicatedFirst" }
local CLIENT_CONTAINERS = { "PlayerScripts", "ReplicatedStorage", "Workspace", "PlayerGui", "Backpack", "Character" }
local SERVER_CONTAINERS =
	{ "ServerScriptService", "Workspace", "ReplicatedStorage", "ReplicatedFirst", "ServerStorage", "Backpack" }
local STARTER_FOLDERS = { "StarterPlayerScripts", "StarterCharacterScripts" }
local WEAK_K = { __mode = "ks" }

local function boot<B>(config: Config, deps: Deps<B>): Place
	local frameSeconds = config.frameSeconds or PlaceBoot.FRAME_SECONDS
	assert(frameSeconds > 0 and frameSeconds < math.huge, "frame duration must be positive and finite")
	local settleSeconds, seed = config.settleSeconds or SETTLE_SECONDS, config.seed or 0
	local group = Scheduler.group { strict = true }
	local courier = Courier.create(group.clock)
	local refused: { string }, closed, stepping, closing, joined = {}, false, false, false, 0
	local seats: { Seat }, history: { { actor: string, engine: Types.Engine } } = {}, {}
	local departures: { string }, hosts: { (client: Client) -> () } = {}, {}
	local actors: { [string]: { subject: Subject, visits: number, ordinal: number } } = {}

	local function refuser(actor: string): (string) -> never
		return function(message: string): never
			refused[#refused + 1] = actor .. ": " .. message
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
		local env, game = engine.environment, engine.game
		env.poke(game, "GameId", config.identity.universeId)
		env.poke(game, "PlaceId", config.identity.placeId)
		env.poke(game, "PlaceVersion", config.identity.placeVersion)
		env.poke(game, "JobId", "simulated-multiplayer-place")
	end
	local function observe(stage: Stage, actor: Actor, player: Instance?)
		if config.observe then
			config.observe(
				stage,
				{ actor = actor.actor, engine = actor.engine, runtime = actor.runtime, player = player }
			)
		end
	end
	local function refusals(failure: string?): string?
		local messages = refused
		refused = {}
		if failure ~= nil then
			local known = false
			for _, message in messages do
				known = known or string.find(message, failure, 1, true) ~= nil
			end
			if not known then
				messages[#messages + 1] = failure
			end
		end
		return if #messages > 0 then table.concat(messages, "\n") else nil
	end
	local function seatOf(actor: string): Seat
		for _, seat in seats do
			if seat.link.actor == actor then
				return seat
			end
		end
		error("actor unavailable: " .. tostring(actor), 0)
	end

	local step: (number?) -> ()
	local function runner(engine: Types.Engine, actor: string, alive: () -> boolean): Run
		local tag, scheduler = { source = "test" }, engine.environment.scheduler
		return function(body: () -> ...unknown, seconds: number?): ...unknown
			if closed or not alive() then
				error("actor unavailable: " .. actor, 0)
			end
			local limit = seconds or RUN_SECONDS
			assert(limit > 0 and limit < math.huge, "run needs a finite positive time limit")
			local results: { n: number, [number]: unknown }? = nil
			local thread = scheduler.spawnTagged(tag, function()
				results = table.pack(pcall(body))
			end)
			local deadline = group.clock() + limit
			local waited, problem = pcall(function(): nil
				while results == nil do
					assert(not stepping, "run cannot wait inside a frame")
					assert(alive(), "actor disconnected: " .. actor)
					assert(
						group.clock() < deadline,
						("%s did not finish within %g simulated seconds"):format(actor, limit)
					)
					step()
				end
				return nil
			end)
			if not waited then
				scheduler.cancel(thread)
				error(problem, 0)
			end
			local finished = assert(results)
			local failure = if finished[1] == true then nil else finished[2]
			if #refused > 0 and not stepping then
				error(refusals(if failure == nil then nil else tostring(failure)), 0)
			elseif finished[1] ~= true then
				error(failure, 0)
			end
			return table.unpack(finished, 2, finished.n)
		end
	end

	local serverBridge = newBridge("server", nil)
	local server = serverBridge.placeEngine()
	local serverEnv = server.environment
	local mounted =
		PlaceBoot.buildTree(server, config.projectPath, { cache = deps.cache, host = deps.host, files = deps.files })
	setmetatable(mounted.sources, WEAK_K)
	local workspace = server.service "Workspace"
	assert(
		serverEnv.propertyOf(workspace, "StreamingEnabled") ~= true or config.streaming == "everything",
		'unsupported_replication: Workspace.StreamingEnabled is on and streaming is not modelled; set streaming = "everything" to replicate every instance to every client'
	)
	identify(server)
	PlaceBoot.mountTextChat(server)
	PlaceBoot.named(server, "Camera", "Camera", workspace)
	serverEnv.poke(workspace, "CurrentCamera", workspace:FindFirstChildOfClass "Camera")
	serverEnv.poke(
		workspace,
		"Terrain",
		workspace:FindFirstChildOfClass "Terrain" or PlaceBoot.named(server, "Terrain", "Terrain", workspace)
	)
	local starterPlayer = server.service "StarterPlayer"
	for _, name in STARTER_FOLDERS do
		if starterPlayer:FindFirstChildOfClass(name) == nil then
			PlaceBoot.named(server, name, name, starterPlayer)
		end
	end

	local serverSide: Remotes.Side =
		{ actor = "server", engine = server, tag = { source = "network" }, refuse = refuser "server" }
	local tracker = Replication.track { engine = server, sources = mounted.sources, refuse = serverSide.refuse }
	local remotes = Remotes.create {
		server = serverSide,
		links = function(): { Remotes.Link }
			local found: { Remotes.Link } = {}
			for i, seat in seats do
				found[i] = seat.link
			end
			return found
		end,
		visible = tracker.visible,
	}
	local ownership = Ownership.create(server)
	local characters = Characters.create { engine = server, mark = tracker.mark, lead = tracker.lead }
	local serverPlayers = server.service "Players"
	local arrivals = serverPlayers.ChildAdded:Connect(function(child: Instance)
		if child.ClassName == "Player" then
			serverEnv.fire(serverPlayers, "PlayerAdded", child)
		end
	end)
	local shutdown: { () -> () }, serverMethods = {}, remotes.serverMethods()
	serverMethods.DataModel = {
		BindToClose = function(_game: Instance, callback: () -> ())
			assert(type(callback) == "function", "BindToClose needs a function")
			shutdown[#shutdown + 1] = callback
		end,
	}
	serverMethods.Player = {
		LoadCharacterAsync = characters.spawn,
		LoadCharacter = characters.spawn,
		Kick = function(player: Instance)
			for _, seat in seats do
				if seat.link.player == player then
					departures[#departures + 1] = seat.link.actor
				end
			end
		end,
	}
	local serverRuntime = PlaceRuntime.create(
		server,
		mounted,
		{ aliases = config.aliases, cache = deps.cache, host = deps.host },
		{
			role = "server",
			ordinal = 0,
			startedAt = 0,
			random = Generator.generator(Generator.derive(seed, "server")),
			methods = serverMethods,
			refuse = serverSide.refuse,
		}
	)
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
	history[1] = { actor = "server", engine = server }

	local function reach(seat: Seat, stage: Stage)
		seat.stage = stage
		observe(stage, seat.client, seat.client.player)
	end
	local function arrive(seat: Seat, batch: () -> (), phase: Phase)
		seat.state.down.send(function()
			batch()
			seat.phase = phase
			if phase == "first" then
				seat.runner.open(FIRST_CONTAINERS)
				reach(seat, "player")
			elseif phase == "loaded" then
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
				if seat.client.player.Character ~= nil then
					reach(seat, "character")
				end
				seat.link.up.reliable.send(function()
					if characters.autoLoads() and seat.link.player.Character == nil then
						characters.spawn(seat.link.player)
					end
				end)
			end
		end)
	end
	local function dispatch()
		tracker.flush()
		for _, seat in seats do
			local pushed, values = seat.pushed, seat.values
			if #pushed == 0 then
				continue
			end
			seat.pushed, seat.values = {}, {}
			for _, entry in pushed do
				local push = values[entry.object][entry.member]
				seat.state.up.send(function()
					if not serverEnv.isAlive(entry.object) then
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
		local current = player.Character
		local character = if current ~= nil then serverEnv.assertInstance(current) else nil
		if character then
			serverEnv.fire(player, "CharacterRemoving", character)
			if serverEnv.isAlive(character) then
				character.Parent = nil
			end
			serverEnv.poke(player, "Character", nil)
		end
		local playerGui = serverEnv.childWhichIsA(player, "PlayerGui")
		if playerGui then
			playerGui:Destroy()
		end
		serverEnv.fire(serverPlayers, "PlayerRemoving", player)
		seat.connected, seat.stage = false, "disconnected"
		table.remove(seats, assert(table.find(seats, seat)))
		remotes.disconnect(seat.link)
		tracker.detach(player)
		player.Parent = nil
		if character then
			CharacterFakes.retire(serverEnv, character)
		end
		seat.close()
		observe("disconnected", seat.client, nil)
	end
	local function raise()
		local text = refusals()
		if text then
			error(text, 0)
		end
	end
	step = function(seconds: number?)
		assert(not closed, "the multiplayer place is closed")
		assert(not stepping, "step cannot run inside a frame")
		local duration = seconds or frameSeconds
		assert(duration >= 0 and duration < math.huge, "frame duration must be finite and nonnegative")
		stepping = true
		local ok, failure = pcall(function(): nil
			dispatch()
			group.elapse(duration)
			courier.advance()
			group.drain(DRAIN_ROUNDS)
			local arriving: { Courier.Lane } = {}
			for _, seat in seats do
				table.move(seat.lanes.arriving, 1, #seat.lanes.arriving, #arriving + 1, arriving)
			end
			courier.deliver(arriving)
			remotes.flush(serverSide)
			group.drain(DRAIN_ROUNDS)
			serverRuntime.frame(duration)
			for _, seat in table.clone(seats) do
				courier.deliver(seat.lanes.leaving)
				remotes.flush(seat.link)
				group.drain(DRAIN_ROUNDS)
				seat.runtime.frame(duration)
			end
			dispatch()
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
			end
			if #departures > 0 then
				local leaving = departures
				departures = {}
				for _, actor in leaving do
					for _, seat in table.clone(seats) do
						if seat.link.actor == actor then
							leave(actor)
						end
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

	local world: Seats.World<B> = {
		config = config,
		deps = deps,
		seed = seed,
		group = group,
		courier = courier,
		server = serverSide,
		sources = mounted.sources,
		remotes = remotes,
		post = tracker.post,
		destroyedAt = tracker.destroyedAt,
		ownership = ownership,
		newBridge = newBridge,
		identify = identify,
		refuser = refuser,
		runner = runner,
		reach = reach,
		depart = function(actor: string)
			departures[#departures + 1] = actor
		end,
	}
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
		local seat = Seats.create(world, { subject = subject, actor = actor, ordinal = ordinal, visit = visit })
		seats[#seats + 1] = seat
		history[#history + 1] = { actor = actor, engine = seat.client.engine }
		seat.link.player.Parent = serverPlayers
		for _, welcome in hosts do
			welcome(seat.client)
		end
		return seat.client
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
	local function settle(seconds: number?)
		local limit = seconds or settleSeconds
		local deadline = group.clock() + limit
		while true do
			local waiting: { string } = {}
			for _, seat in seats do
				local player = seat.link.player
				local expected, reason: string? = player.Character, "at stage " .. seat.stage
				if characters.autoLoads() and characters.dead(player) then
					reason = "waits for its respawn"
				elseif expected ~= nil and tracker.visible(serverEnv.assertInstance(expected), player) then
					local copy = seat.mirror.toClient(serverEnv.assertInstance(expected))
					if seat.stage == "character" then
						reason = if copy ~= nil and seat.client.player.Character == copy
							then nil
							else "waits for its new character"
					end
				elseif seat.stage == "character" or seat.stage == "client" and not characters.autoLoads() then
					reason = nil
				end
				if reason then
					waiting[#waiting + 1] = seat.link.actor .. " " .. reason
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
	local function close()
		if closed or closing then
			return
		end
		assert(not stepping, "close cannot run inside a frame")
		closing = true
		local unfinished: string? = nil
		if not serverEnv.scheduler.halted() then
			local callbacks = shutdown
			shutdown = {}
			local pending = #callbacks
			for _, callback in callbacks do
				serverEnv.scheduler.spawnTagged({ source = "BindToClose" }, function()
					local ok, failure = pcall(callback)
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
					unfinished = tostring(failure)
					break
				end
			end
			if unfinished == nil and pending > 0 then
				unfinished = ("%d BindToClose callback(s) did not finish within %d simulated seconds"):format(
					pending,
					CLOSE_SECONDS
				)
			end
		end
		for _, seat in table.clone(seats) do
			seat.connected = false
			seat.close()
		end
		closed = true
		table.clear(seats)
		arrivals:Disconnect()
		characters.close()
		serverRunner.close()
		ownership.close()
		tracker.close()
		for index = #serverRuntime.closeHandlers, 1, -1 do
			serverRuntime.closeHandlers[index]()
		end
		serverBridge.close()
		local problems = refusals(unfinished)
		if problems then
			error(problems, 0)
		end
	end
	local function diagnostics(): { Diagnostic }
		local found: { Diagnostic } = {}
		for _, entry in history do
			for _, item in entry.engine.diagnostics do
				found[#found + 1] = { actor = entry.actor, kind = item.kind, text = item.text, source = item.source }
			end
		end
		return found
	end

	local booted, problem = pcall(function(): nil
		serverRunner.open(SERVER_CONTAINERS)
		for _ = 1, SERVER_FRAMES do
			step()
		end
		observe("server", serverActor, nil)
		for _, subject in config.clients or {} do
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
			for i, seat in seats do
				found[i] = seat.client
			end
			return found
		end,
		client = function(actor: string): Client
			return seatOf(actor).client
		end,
		join = join,
		disconnect = function(actor: string)
			assert(not stepping, "disconnect cannot run inside a frame; call Player:Kick there")
			leave(actor)
			raise()
		end,
		rejoin = function(actor: string, subject: Subject?): Client
			assert(not closed, "the multiplayer place is closed")
			local known = actors[actor]
			assert(known, "unknown actor: " .. tostring(actor))
			for _, seat in seats do
				assert(seat.link.actor ~= actor, actor .. " is already connected")
			end
			local returning = subject or known.subject
			assert(returning.userId == known.subject.userId, actor .. " must rejoin with the same userId")
			known.visits, known.subject = known.visits + 1, returning
			return connect(returning, actor, known.ordinal, known.visits)
		end,
		respawn = function(actor: string)
			characters.spawn(seatOf(actor).link.player)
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
					lines[#lines + 1] = ("%s %s %s: %s"):format(entry.kind, entry.actor, entry.source, head)
				end
			end
			return lines
		end,
		host = function(options: HostOptions?): Core.CaseHost
			local clients: { Cases.Actor }, settings: HostOptions = {}, options or {}
			for i, seat in seats do
				clients[i] = seat.client
			end
			local made, welcome = Cases.host {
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
			}
			hosts[#hosts + 1] = welcome
			return made
		end,
		close = close,
	}
end

return { boot = boot, EXECUTOR = EXECUTOR, MAX_CLIENTS = MAX_CLIENTS }
