--!strict

local PlaceRuntime = require "./place-runtime"
local Types = require "./place-types"
local PlaceTree = require "./place-tree"
local Shape = require "../core/shape"
local SpatialQueries = require "./spatial-query-fakes"

type Instance = PlaceRuntime.Instance
export type Engine = PlaceRuntime.Engine
type Runtime = PlaceRuntime.Runtime
export type Host<B = unknown, C = PlaceRuntime.Chunk> = PlaceRuntime.Host<B, C>
export type Cache<B = unknown, C = PlaceRuntime.Chunk> = PlaceRuntime.Cache<B, C>
export type Mounted = PlaceRuntime.Mounted
export type Files = PlaceTree.Files
export type Opaque = PlaceTree.Opaque
export type TreeDeps<B = unknown> = PlaceTree.TreeDeps<B>
export type Viewport = { x: number, y: number }
export type Subject = { name: string, userId: number, jobId: string }
export type Identity = { universeId: number, placeId: number, placeVersion: number }
export type Stage = "server" | "player" | "client" | "viewport" | "character" | "settled"
export type View = { engine: Engine, runtime: Runtime, player: Instance?, playerGui: Instance? }
export type Observer = (stage: Stage, view: View) -> ()
export type Attributes = { character: string?, workspace: string? }
export type Config = {
	projectPath: string,
	identity: Identity,
	subject: Subject,
	aliases: { [string]: string },
	firstViewport: Viewport,
	finalViewport: Viewport,
	frames: number?,
	frameSeconds: number?,
	settleEarly: boolean?,
	engineProvidedInput: boolean,
	attributes: Attributes?,
	opaque: Opaque?,
	stabilize: ((line: string) -> string)?,
	observe: Observer?,
}
export type Deps<B = unknown> = { newEngine: () -> Engine, cache: Cache<B>, host: Host<B>, files: Files }
export type GroundOptions = {
	read top: number?,
	read depth: number?,
	read ignore: { Instance }?,
	read only: { Instance }?,
	read includeWater: boolean?,
	read respectCanCollide: boolean?,
	read collisionGroup: string?,
}
export type GroundHit = { y: number, slopeDegrees: number, instance: Instance, material: unknown }
export type GroundArea = {
	read minX: number,
	read maxX: number,
	read minZ: number,
	read maxZ: number,
	read step: number,
}
export type GroundSurvey = {
	samples: number,
	misses: { { x: number, z: number } },
	lowest: number?,
	highest: number?,
	steepest: number?,
}
export type GroundSampler = {
	read at: (x: number, z: number) -> GroundHit?,
	read survey: (area: GroundArea) -> GroundSurvey,
}
export type Report = {
	engine: Engine,
	runtime: Runtime,
	mounted: Mounted,
	player: Instance,
	playerGui: Instance,
	diagnostics: { PlaceRuntime.Diagnostic },
	serverScripts: { string },
	clientScripts: { string },
	firstScripts: { Instance },
	roots: { string },
	mountedRoots: { string },
	lines: { string },
	step: () -> (),
}

local buildTree, named = PlaceTree.buildTree, PlaceTree.named
local FRAME_SECONDS = 1 / 60
local DEFAULT_FRAME_BUDGET, SETTLE_WARMUP_FRAMES, SETTLE_IDLE_FRAMES = 240, 2, 2
local COMMIT_PATTERN = string.rep("%x", 40)
local COMMIT_TOKEN = "<commit>"
local SERVER_SOURCES = {
	{ service = "ServerScriptService", legacy = true },
	{ service = "Workspace", legacy = true },
	{ service = "ReplicatedStorage", legacy = false },
	{ service = "ReplicatedFirst", legacy = false },
	{ service = "ServerStorage", legacy = false },
}
local CHAT_CONFIGS = {
	"ChatWindowConfiguration",
	"ChatInputBarConfiguration",
	"BubbleChatConfiguration",
	"ChannelTabsConfiguration",
}

local function stabilizeCommit(line: string): string
	return (string.gsub(line, COMMIT_PATTERN, COMMIT_TOKEN))
end

local function scriptsUnder(container: Instance, context: string, legacy: boolean, out: { Instance })
	for _, child in container:GetChildren() do
		local class = child.ClassName
		local mode = if class == "Script" then tostring(child.RunContext):match "([^%.]+)$" or "Legacy" else "Legacy"
		local selected = if class == "LocalScript"
			then legacy and context == "Client"
			elseif class == "Script" then mode == context or (legacy and context == "Server" and mode == "Legacy")
			else false
		if selected and child.Disabled ~= true and child.Enabled ~= false then
			out[#out + 1] = child
		end
		scriptsUnder(child, context, legacy, out)
	end
end

local function mountCharacterInput(engine: Engine, player: Instance)
	local character =
		named(engine, "InputContext", "CharacterContext", named(engine, "Folder", "InputContexts", player))
	named(engine, "InputAction", "MoveAction", character)
	named(engine, "InputAction", "JumpAction", character)
end

local function mountTextChat(engine: Engine)
	local textChat = engine.service "TextChatService"
	for _, name in CHAT_CONFIGS do
		if textChat:FindFirstChild(name) == nil then
			named(engine, name, name, textChat)
		end
	end
	local channels = textChat:FindFirstChild "TextChannels" or named(engine, "Folder", "TextChannels", textChat)
	if channels:FindFirstChild "RBXGeneral" == nil then
		named(engine, "TextChannel", "RBXGeneral", channels)
	end
end

local function run<B>(config: Config, deps: Deps<B>): Report
	local frameSeconds = config.frameSeconds or FRAME_SECONDS
	assert(frameSeconds > 0 and frameSeconds < math.huge, "frame duration must be positive and finite")
	Types.checkViewport("final viewport", config.finalViewport)
	local engine = deps.newEngine()
	local env = engine.environment
	local treeDeps = { cache = deps.cache, host = deps.host, files = deps.files, opaque = config.opaque }
	local mounted = buildTree(engine, config.projectPath, treeDeps)
	local runtime =
		PlaceRuntime.create(engine, mounted, { aliases = config.aliases, cache = deps.cache, host = deps.host })
	local watcher, identified: Instance?, identifiedGui: Instance? = config.observe, nil, nil
	local function reachedStage(stage: Stage)
		if watcher ~= nil then
			watcher(stage, { engine = engine, runtime = runtime, player = identified, playerGui = identifiedGui })
		end
	end

	env.poke(engine.game, "GameId", config.identity.universeId)
	env.poke(engine.game, "PlaceId", config.identity.placeId)
	env.poke(engine.game, "JobId", config.subject.jobId)
	env.poke(engine.game, "PlaceVersion", config.identity.placeVersion)

	local players, workspace = engine.service "Players", engine.service "Workspace"
	local replicatedFirst, starterPlayer = engine.service "ReplicatedFirst", engine.service "StarterPlayer"

	local camera = engine.newInstance("Camera", true)
	if config.engineProvidedInput then
		env.poke(camera, "CameraType", engine.datatypes.Enum.CameraType.Custom)
	end
	env.poke(camera, "Name", "Camera")
	env.poke(camera, "ViewportSize", engine.datatypes.Vector2.new(config.firstViewport.x, config.firstViewport.y))
	camera.Parent = workspace
	env.poke(workspace, "CurrentCamera", camera)
	env.poke(workspace, "Terrain", named(engine, "Terrain", "Terrain", workspace))

	local function launch(entries: { Instance }, context: string, names: { string })
		for _, entry in entries do
			names[#names + 1] = entry:GetFullName()
			runtime.runScript(entry, context)
		end
	end
	local serverNames: { string }, serverScripts: { Instance } = {}, {}
	for _, source in SERVER_SOURCES do
		scriptsUnder(engine.service(source.service), "Server", source.legacy, serverScripts)
	end
	launch(serverScripts, "server", serverNames)
	for _ = 1, 4 do
		runtime.step(frameSeconds)
	end
	reachedStage "server"

	local player = engine.newInstance("Player", true)
	env.poke(player, "Name", config.subject.name)
	env.poke(player, "UserId", config.subject.userId)
	env.poke(player, "DisplayName", config.subject.name)
	local playerGui = named(engine, "PlayerGui", "PlayerGui", player)
	local seenRoots: { [string]: boolean } = {}
	playerGui.ChildAdded:Connect(function(child: Instance)
		seenRoots[tostring(child.Name)] = true
	end)
	local playerScripts = named(engine, "PlayerScripts", "PlayerScripts", player)
	named(engine, "Backpack", "Backpack", player)
	env.poke(players, "LocalPlayer", player)
	runtime.localPlayer = player
	if config.engineProvidedInput then
		mountCharacterInput(engine, player)
	end
	mountTextChat(engine)
	player.Parent = players
	env.fire(players, "PlayerAdded", player)
	for _ = 1, 2 do
		runtime.step(frameSeconds)
	end
	identified, identifiedGui = player, playerGui
	reachedStage "player"

	local clientNames: { string }, firstScripts: { Instance } = {}, {}
	scriptsUnder(replicatedFirst, "Client", true, firstScripts)
	launch(firstScripts, "client", clientNames)
	local starterScripts = starterPlayer:FindFirstChild "StarterPlayerScripts"
	if starterScripts ~= nil then
		for _, child in starterScripts:GetChildren() do
			child.Parent = playerScripts
		end
	end
	local playerLocalScripts: { Instance } = {}
	scriptsUnder(playerScripts, "Client", true, playerLocalScripts)
	scriptsUnder(engine.service "ReplicatedStorage", "Client", false, playerLocalScripts)
	scriptsUnder(workspace, "Client", false, playerLocalScripts)
	launch(playerLocalScripts, "client", clientNames)
	runtime.step(frameSeconds)
	reachedStage "client"

	env.poke(camera, "ViewportSize", engine.datatypes.Vector2.new(config.finalViewport.x, config.finalViewport.y))
	runtime.step(frameSeconds)
	reachedStage "viewport"

	local loadedCharacter = player.Character
	if loadedCharacter == nil then
		local made = engine.newInstance("Model", true)
		env.poke(made, "Name", tostring(player.Name))
		local root = named(engine, "Part", "HumanoidRootPart", made)
		named(engine, "Part", "Head", made)
		local humanoid = engine.newInstance("Humanoid", true)
		humanoid.Parent = made
		engine.newInstance("Animator", true).Parent = humanoid
		env.poke(made, "PrimaryPart", root)
		made.Parent = workspace
		env.poke(player, "Character", made)
		env.fire(player, "CharacterAdded", made)
		loadedCharacter = made
	end
	local character = env.assertInstance(loadedCharacter)
	if config.engineProvidedInput then
		local humanoid = character:FindFirstChildOfClass "Humanoid"
		if humanoid ~= nil then
			env.poke(camera, "CameraSubject", humanoid)
		end
	end
	runtime.step(frameSeconds)
	reachedStage "character"

	local attributes = config.attributes
	if attributes ~= nil then
		if attributes.character ~= nil then
			character:SetAttribute(attributes.character, true)
		end
		if attributes.workspace ~= nil then
			workspace:SetAttribute(attributes.workspace, true)
		end
	end
	local runService, stats = engine.service "RunService", engine.service "Stats"
	local function quiescent(): boolean
		return env.scheduler.pending() == 0
			and next(runtime.renderSteps) == nil
			and env.connectionsOf(env.heartbeat) == 0
			and env.connectionsOf(env.tweens) == 0
			and env.connectionsOfInstance(runService) == 0
			and env.connectionsOfInstance(stats) == 0
	end
	local budget, idle = config.frames or DEFAULT_FRAME_BUDGET, 0
	for frame = 1, budget do
		local quietBefore, beforeDiagnostics = if config.settleEarly then quiescent() else false, #engine.diagnostics
		runtime.step(frameSeconds)
		if config.settleEarly then
			idle = if quietBefore and quiescent() and #engine.diagnostics == beforeDiagnostics then idle + 1 else 0
			if frame >= SETTLE_WARMUP_FRAMES and idle >= SETTLE_IDLE_FRAMES then
				break
			end
		end
	end
	reachedStage "settled"

	local roots: { string }, mountedRoots: { string } = {}, {}
	for _, child in playerGui:GetChildren() do
		local childName = tostring(child.Name)
		roots[#roots + 1] = childName
		seenRoots[childName] = true
	end
	table.sort(roots)
	for name in seenRoots do
		mountedRoots[#mountedRoots + 1] = name
	end
	table.sort(mountedRoots)

	local stabilize, lines: { string } = config.stabilize or stabilizeCommit, {}
	for _, entry in engine.diagnostics do
		if entry.kind == "error" or entry.kind == "warn" then
			local head = stabilize(string.match(entry.text, "^([^\n]*)") or entry.text)
			lines[#lines + 1] = ("%s %s: %s"):format(entry.kind, entry.source, head)
		end
	end

	return {
		engine = engine,
		runtime = runtime,
		mounted = mounted,
		player = player,
		playerGui = playerGui,
		diagnostics = engine.diagnostics,
		serverScripts = serverNames,
		clientScripts = clientNames,
		firstScripts = firstScripts,
		roots = roots,
		mountedRoots = mountedRoots,
		lines = lines,
		step = function()
			runtime.step(frameSeconds)
		end,
	}
end

local function groundSampler(engine: Engine, options: GroundOptions?): GroundSampler
	local settings: GroundOptions = options or {}
	local top, depth = settings.top or 4096, settings.depth or 8192
	assert(Shape.finite(top), "the ground sampler top must be finite")
	assert(depth > 0 and depth <= 15000, "the ground sampler depth must lie above 0 and at most 15000 studs")
	assert(settings.ignore == nil or settings.only == nil, "choose ignore or only for the ground sampler, not both")
	local types, world = engine.datatypes, engine.service "Workspace"
	local params = types.RaycastParams.new()
	params.FilterType = types.Enum.RaycastFilterType[if settings.only ~= nil then "Include" else "Exclude"]
	local filter: { unknown } = {}
	for index, instance in settings.only or settings.ignore or {} do
		filter[index] = instance
	end
	params.FilterDescendantsInstances = filter
	params.IgnoreWater = settings.includeWater ~= true
	params.RespectCanCollide = settings.respectCanCollide == true
	params.CollisionGroup = settings.collisionGroup or "Default"
	local reach = types.Vector3.new(0, -depth, 0)
	local cast = engine.environment.method(world, "Raycast")
	local function at(x: number, z: number): GroundHit?
		local value = cast(world, types.Vector3.new(x, top, z), reach, params)
		if value == nil then
			return nil
		end
		local hit = SpatialQueries.expectResult(value)
		return {
			y = hit.Position.Y,
			slopeDegrees = math.deg(math.acos(math.clamp(hit.Normal.Y, -1, 1))),
			instance = hit.Instance,
			material = hit.Material,
		}
	end
	return {
		at = at,
		survey = function(area: GroundArea): GroundSurvey
			assert(area.step > 0 and area.step < math.huge, "a ground survey step must be positive and finite")
			assert(area.maxX >= area.minX and area.maxZ >= area.minZ, "a ground survey area must not be reversed")
			local survey: GroundSurvey = { samples = 0, misses = {}, lowest = nil, highest = nil, steepest = nil }
			for x = area.minX, area.maxX, area.step do
				for z = area.minZ, area.maxZ, area.step do
					survey.samples += 1
					local hit = at(x, z)
					if hit == nil then
						table.insert(survey.misses, { x = x, z = z })
						continue
					end
					survey.lowest = math.min(survey.lowest or hit.y, hit.y)
					survey.highest = math.max(survey.highest or hit.y, hit.y)
					survey.steepest = math.max(survey.steepest or 0, hit.slopeDegrees)
				end
			end
			return survey
		end,
	}
end

local function createRuntime<B>(engine: Engine, mounted: Mounted, options: PlaceRuntime.Options<B>): Runtime
	return PlaceRuntime.create(engine, mounted, options)
end

return {
	COMMIT_TOKEN = COMMIT_TOKEN,
	FRAME_SECONDS = FRAME_SECONDS,
	stabilizeCommit = stabilizeCommit,
	globToPattern = PlaceTree.globToPattern,
	groundSampler = groundSampler,
	scriptClass = PlaceTree.scriptClass,
	buildTree = buildTree,
	createCache = PlaceRuntime.createCache,
	createRuntime = createRuntime,
	mountCharacterInput = mountCharacterInput,
	mountTextChat = mountTextChat,
	named = named,
	resolveAlias = PlaceRuntime.resolveAlias,
	run = run,
}
