--!strict
local Characters = require "./multiplayer-characters"
local FixtureBridge = require "./fixture-bridge"
local Generator = require "../core/random"
local MultiplayerTypes = require "./multiplayer-types"
local Ownership = require "./multiplayer-ownership"
local PlaceBoot = require "./place-boot"
local PlaceRuntime = require "./place-runtime"
local Remotes = require "./multiplayer-remotes"
local Replication = require "./multiplayer-replication"
local Scripts = require "./multiplayer-scripts"
local Types = require "./place-types"

type Instance = Types.Instance
export type Session = {
	seats: { MultiplayerTypes.Seat },
	departures: { string },
	closed: boolean,
	stepping: boolean,
	clock: () -> number,
	step: () -> (),
}

local RUN_SECONDS = 10
local CLOSE_SECONDS = 30
local WEAK_K = { __mode = "ks" }
local STARTER_FOLDERS = { "StarterPlayerScripts", "StarterCharacterScripts" }

local function identify(engine: Types.Engine, identity: PlaceBoot.Identity)
	local env, game = engine.environment, engine.game
	env.poke(game, "GameId", identity.universeId)
	env.poke(game, "PlaceId", identity.placeId)
	env.poke(game, "PlaceVersion", identity.placeVersion)
	env.poke(game, "JobId", "simulated-multiplayer-place")
end

local function create<B>(
	session: Session,
	config: MultiplayerTypes.Config,
	deps: MultiplayerTypes.Deps<B>,
	bridge: FixtureBridge.Bridge
)
	local refused: { string } = {}
	local function refuser(actor: string): (string) -> never
		return function(message: string): never
			refused[#refused + 1] = actor .. ": " .. message
			error(message, 0)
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
	local function raise()
		local text = refusals()
		if text then
			error(text, 0)
		end
	end
	local function run(engine: Types.Engine, actor: string, alive: () -> boolean): MultiplayerTypes.Run
		local tag, scheduler = { source = "test" }, engine.environment.scheduler
		return function(body: () -> ...unknown, seconds: number?): ...unknown
			if session.closed or not alive() then
				error("actor unavailable: " .. actor, 0)
			end
			local limit = seconds or RUN_SECONDS
			assert(limit > 0 and limit < math.huge, "run needs a finite positive time limit")
			local results: { n: number, [number]: unknown }? = nil
			local thread = scheduler.spawnTagged(tag, function()
				results = table.pack(pcall(body))
			end)
			local deadline = session.clock() + limit
			local waited, problem = pcall(function(): nil
				while results == nil do
					assert(not session.stepping, "run cannot wait inside a frame")
					assert(alive(), "actor disconnected: " .. actor)
					assert(
						session.clock() < deadline,
						("%s did not finish within %g simulated seconds"):format(actor, limit)
					)
					session.step()
				end
				return nil
			end)
			if not waited then
				scheduler.cancel(thread)
				error(problem, 0)
			end
			local finished = assert(results)
			local failure = if finished[1] == true then nil else finished[2]
			if #refused > 0 and not session.stepping then
				error(refusals(if failure == nil then nil else tostring(failure)), 0)
			elseif finished[1] ~= true then
				error(failure, 0)
			end
			return table.unpack(finished, 2, finished.n)
		end
	end
	local server = bridge.placeEngine()
	local serverEnv = server.environment
	local mounted =
		PlaceBoot.buildTree(server, config.projectPath, { cache = deps.cache, host = deps.host, files = deps.files })
	setmetatable(mounted.sources, WEAK_K)
	local workspace = server.service "Workspace"
	assert(
		serverEnv.propertyOf(workspace, "StreamingEnabled") ~= true or config.streaming == "everything",
		'unsupported_replication: Workspace.StreamingEnabled is on and streaming is not modelled; set streaming = "everything" to replicate every instance to every client'
	)
	identify(server, config.identity)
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
			for i, seat in session.seats do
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
			for _, seat in session.seats do
				if seat.link.player == player then
					table.insert(session.departures, seat.link.actor)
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
			random = Generator.generator(Generator.derive(config.seed or 0, "server")),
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
	local serverActor: MultiplayerTypes.Actor = {
		actor = "server",
		engine = server,
		runtime = serverRuntime,
		bridge = bridge,
		run = run(server, "server", function(): boolean
			return true
		end),
		scripts = serverRunner.names,
	}

	return {
		refuser = refuser,
		refusals = refusals,
		raise = raise,
		run = run,
		actor = serverActor,
		side = serverSide,
		sources = mounted.sources,
		players = serverPlayers,
		runtime = serverRuntime,
		runner = serverRunner,
		tracker = tracker,
		remotes = remotes,
		ownership = ownership,
		characters = characters,
		shutdown = function(): string?
			if serverEnv.scheduler.halted() then
				return nil
			end
			local callbacks = table.clone(shutdown)
			table.clear(shutdown)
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
			local deadline = session.clock() + CLOSE_SECONDS
			while pending > 0 and session.clock() < deadline do
				local ok, failure = pcall(session.step)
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
		end,
		releaseCharacter = function(player: Instance): Instance?
			local current = player.Character
			if current == nil then
				return nil
			end
			local character = serverEnv.assertInstance(current)
			serverEnv.fire(player, "CharacterRemoving", character)
			if serverEnv.isAlive(character) then
				character.Parent = nil
			end
			serverEnv.poke(player, "Character", nil)
			return character
		end,
		close = function()
			arrivals:Disconnect()
			characters.close()
			serverRunner.close()
			ownership.close()
			tracker.close()
			for index = #serverRuntime.closeHandlers, 1, -1 do
				serverRuntime.closeHandlers[index]()
			end
			bridge.close()
		end,
	}
end

export type Server = typeof(create(...))

return { create = create, identify = identify }
