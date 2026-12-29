--!strict
local Cases = require "./multiplayer-cases"
local CharacterFakes = require "./character-fakes"
local Characters = require "./multiplayer-characters"
local Core = require "../core"
local Courier = require "./multiplayer-courier"
local FixtureBridge = require "./fixture-bridge"
local MultiplayerTypes = require "./multiplayer-types"
local Native = require "./experience-host"
local PlaceBoot = require "./place-boot"
local Replication = require "./multiplayer-replication"
local Scheduler = require "./scheduler"
local Server = require "./multiplayer-server"
local Seats = require "./multiplayer-seat"
local Types = require "./place-types"
local UiLayout = require "./ui-layout"

type Instance = Types.Instance
type Stage = MultiplayerTypes.Stage
type Seat = MultiplayerTypes.Seat
type Phase = MultiplayerTypes.Phase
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
local SETTLE_SECONDS = 10
local FIRST_CONTAINERS = { "ReplicatedFirst" }
local CLIENT_CONTAINERS = { "PlayerScripts", "ReplicatedStorage", "Workspace", "PlayerGui", "Backpack", "Character" }
local SERVER_CONTAINERS =
	{ "ServerScriptService", "Workspace", "ReplicatedStorage", "ReplicatedFirst", "ServerStorage", "Backpack" }

local function boot<B>(config: Config, deps: Deps<B>): Place
	local frameSeconds = config.frameSeconds or PlaceBoot.FRAME_SECONDS
	assert(frameSeconds > 0 and frameSeconds < math.huge, "frame duration must be positive and finite")
	local settleSeconds, seed = config.settleSeconds or SETTLE_SECONDS, config.seed or 0
	local group = Scheduler.group { strict = true }
	local courier = Courier.create(group.clock)
	local closing, joined = false, 0
	local seats: { Seat }, history: { { actor: string, engine: Types.Engine } } = {}, {}
	local hosts: { (client: Client) -> () } = {}
	local actors: { [string]: { subject: Subject, visits: number, ordinal: number } } = {}

	local function newBridge(actor: string, layout: UiLayout.Options?): (FixtureBridge.Bridge, Scheduler.Scheduler)
		local member = group.member()
		local bridge = deps.newBridge({ scheduler = member, layout = layout }, actor)
		assert(
			bridge.environment.scheduler == member,
			"newBridge must pass options.scheduler to the bridge that it creates"
		)
		return bridge, member
	end
	local function observe(stage: Stage, actor: Actor, player: Instance?)
		if config.observe then
			config.observe(
				stage,
				{ actor = actor.actor, engine = actor.engine, runtime = actor.runtime, player = player }
			)
		end
	end
	local function findSeat(actor: string): Seat?
		for _, seat in seats do
			if seat.link.actor == actor then
				return seat
			end
		end
		return nil
	end
	local function seatOf(actor: string): Seat
		local seat = findSeat(actor)
		if seat == nil then
			error("actor unavailable: " .. tostring(actor), 0)
		end
		return seat
	end
	local function clients(): { Client }
		local found: { Client } = {}
		for i, seat in seats do
			found[i] = seat.client
		end
		return found
	end

	local step: (number?) -> ()
	local session: Server.Session = {
		seats = seats,
		departures = {},
		closed = false,
		stepping = false,
		clock = group.clock,
		step = function()
			step()
		end,
	}
	local serverBridge = newBridge("server", nil)
	local host = Server.create(session, config, deps, serverBridge)
	local serverActor, serverSide, serverPlayers, serverRuntime = host.actor, host.side, host.players, host.runtime
	local serverEnv = serverActor.engine.environment
	local tracker, remotes, ownership, characters = host.tracker, host.remotes, host.ownership, host.characters
	history[1] = { actor = "server", engine = serverActor.engine }

	local function reach(seat: Seat, stage: Stage)
		seat.stage = stage
		observe(stage, seat.client, seat.client.player)
	end
	local function arrive(seat: Seat, part: Replication.Snapshot, phase: Phase)
		local batch = tracker.snapshot(seat.link.player, part)
		seat.snapshots += 1
		seat.state.down.send(function()
			seat.mirror.apply(batch)
			seat.phase = phase
			if phase == "first" then
				seat.runner.open(FIRST_CONTAINERS)
				reach(seat, "player")
			elseif phase == "loaded" then
				local engine = seat.client.engine
				local playerScripts = assert(engine.environment.childWhichIsA(seat.client.player, "PlayerScripts"))
				Characters.copy(engine.service("StarterPlayer"):FindFirstChild "StarterPlayerScripts", playerScripts)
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
		local character = host.releaseCharacter(player)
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
	step = function(seconds: number?)
		assert(not session.closed, "the multiplayer place is closed")
		assert(not session.stepping, "step cannot run inside a frame")
		local duration = seconds or frameSeconds
		assert(duration >= 0 and duration < math.huge, "frame duration must be finite and nonnegative")
		session.stepping = true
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
					arrive(seat, "first", "first")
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
					arrive(seat, "rest", "loaded")
					tracker.loaded(seat.link.player)
				end
			end
			if #session.departures > 0 then
				local leaving = session.departures
				session.departures = {}
				for _, actor in leaving do
					if findSeat(actor) then
						leave(actor)
					end
				end
			end
			return nil
		end)
		session.stepping = false
		host.raise()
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
		session = session,
		host = host,
		newBridge = newBridge,
		reach = reach,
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
		assert(not session.closed, "the multiplayer place is closed")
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
		if session.closed or closing then
			return
		end
		assert(not session.stepping, "close cannot run inside a frame")
		closing = true
		local unfinished = host.shutdown()
		for _, seat in table.clone(seats) do
			seat.connected = false
			seat.close()
		end
		session.closed = true
		table.clear(seats)
		host.close()
		local problems = host.refusals(unfinished)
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
		host.runner.open(SERVER_CONTAINERS)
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
		clients = clients,
		client = function(actor: string): Client
			return seatOf(actor).client
		end,
		join = join,
		disconnect = function(actor: string)
			assert(not session.stepping, "disconnect cannot run inside a frame; call Player:Kick there")
			leave(actor)
			host.raise()
		end,
		rejoin = function(actor: string, subject: Subject?): Client
			assert(not session.closed, "the multiplayer place is closed")
			local known = actors[actor]
			assert(known, "unknown actor: " .. tostring(actor))
			assert(findSeat(actor) == nil, actor .. " is already connected")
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
			local settings: HostOptions = options or {}
			local made, welcome = Cases.host {
				executor = EXECUTOR,
				environment = { host = "simulator", clients = tostring(#seats), seed = tostring(seed) },
				server = serverActor,
				clients = clients(),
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
