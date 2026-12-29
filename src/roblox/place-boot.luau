--!strict

local PlaceRuntime = require "./place-runtime"
local Paths = require "../core/path"
local Shape = require "../core/shape"
local SpatialQueries = require "./spatial-query-fakes"

type Instance = PlaceRuntime.Instance
export type Engine = PlaceRuntime.Engine
type Runtime = PlaceRuntime.Runtime
type ProjectNode = {
	[string]: unknown,
	["$path"]: string?,
	["$className"]: string?,
	["$properties"]: { [string]: unknown }?,
	["$attributes"]: { [string]: unknown }?,
}
type Project = { globIgnorePaths: { string }?, emitLegacyScripts: boolean?, tree: ProjectNode }
export type Host<B = unknown, C = PlaceRuntime.Chunk> = PlaceRuntime.Host<B, C>
export type Cache<B = unknown, C = PlaceRuntime.Chunk> = PlaceRuntime.Cache<B, C>
export type Mounted = PlaceRuntime.Mounted
export type Files = {
	read exists: (path: string) -> boolean,
	read fileType: (path: string) -> string,
	read listDirectory: (path: string) -> { { name: string, type: string } },
}
export type Opaque =
	{ attribute: string?, fill: ((engine: PlaceRuntime.Engine, object: Instance, path: string) -> ())? }
export type TreeDeps<B = unknown> = { cache: Cache<B>, host: Host<B>, files: Files, opaque: Opaque? }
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

local FRAME_SECONDS = 1 / 60
local DEFAULT_FRAME_BUDGET, SETTLE_WARMUP_FRAMES, SETTLE_IDLE_FRAMES = 240, 2, 2
local COMMIT_PATTERN = string.rep("%x", 40)
local COMMIT_TOKEN = "<commit>"
local INIT_CLASSES: { [string]: string } = {
	["init.luau"] = "ModuleScript",
	["init.client.luau"] = "LocalScript",
	["init.server.luau"] = "Script",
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

local function globToPattern(glob: string): string
	local out, index = { "^" }, 1
	while index <= #glob do
		local char = string.sub(glob, index, index)
		if char == "*" and string.sub(glob, index + 1, index + 1) == "*" then
			out[#out + 1] = ".*"
			index += if string.sub(glob, index + 2, index + 2) == "/" then 3 else 2
		else
			out[#out + 1] = if char == "*"
				then "[^/]*"
				elseif char == "?" then "[^/]"
				elseif string.match(char, "[%^%$%(%)%%%.%[%]%+%-]") ~= nil then "%" .. char
				else char
			index += 1
		end
	end
	out[#out + 1] = "$"
	return table.concat(out)
end

local function ignored(path: string, patterns: { string }): boolean
	for _, pattern in patterns do
		if string.match(path, pattern) ~= nil then
			return true
		end
	end
	return false
end

local function scriptClass(fileName: string): (string?, string?)
	local client = string.match(fileName, "^(.+)%.client%.luau$")
	if client ~= nil then
		return "LocalScript", client
	end
	local server = string.match(fileName, "^(.+)%.server%.luau$")
	if server ~= nil then
		return "Script", server
	end
	local module = string.match(fileName, "^(.+)%.luau$")
	return if module ~= nil then "ModuleScript" else nil, module
end

local function projectField(value: unknown, key: unknown): unknown
	assert(type(value) == "table", "expected project table")
	for name, item in value do
		if name == key then
			return item
		end
	end
	return nil
end

local function projectNode(value: unknown): ProjectNode
	local fields = Shape.record(value, "project node")
	local path, className = fields["$path"], fields["$className"]
	assert(path == nil or type(path) == "string", "project path must be a string")
	assert(className == nil or type(className) == "string", "project class must be a string")
	local node: ProjectNode = {}
	for key, item in fields do
		node[key] = item
	end
	node["$path"], node["$className"] = path, className
	if fields["$properties"] ~= nil then
		node["$properties"] = Shape.record(fields["$properties"], "project properties")
	end
	if fields["$attributes"] ~= nil then
		node["$attributes"] = Shape.record(fields["$attributes"], "project attributes")
	end
	return node
end

local function decodeProject(value: unknown): Project
	local fields = Shape.record(value, "project")
	local ignorePaths, paths: { string }? = fields.globIgnorePaths, nil
	if ignorePaths ~= nil then
		assert(type(ignorePaths) == "table", "project ignores must be an array")
		paths = {}
		for index, path in ignorePaths do
			assert(type(index) == "number" and type(path) == "string", "project ignore must be a string")
			paths[index] = path
		end
	end
	local legacy = fields.emitLegacyScripts
	assert(legacy == nil or type(legacy) == "boolean", "project legacy scripts must be a boolean")
	return { globIgnorePaths = paths, emitLegacyScripts = legacy, tree = projectNode(fields.tree) }
end

local function numbers(value: unknown, count: number): { number }
	assert(type(value) == "table" and #value == count, "invalid project datatype component count")
	local result: { number } = {}
	for index, component in value do
		assert(type(index) == "number" and type(component) == "number", "project datatype requires numeric components")
		result[index] = component
	end
	return result
end

local function projectValue(engine: PlaceRuntime.Engine, declared: string?, value: unknown): unknown
	local category = if declared then string.match(declared, "^Enum%.(.+)$") else nil
	if category then
		local family = engine.datatypes.Enum[category]
		if type(value) == "string" then
			return family[value]
		elseif type(value) == "table" then
			local ordinal = Shape.record(value, "project enum").Enum
			for _, item in family:GetEnumItems() do
				if item.Value == ordinal then
					return item
				end
			end
		end
		error("project property requires a declared Enum." .. category)
	end
	if type(value) ~= "table" or declared == nil then
		return value
	end
	local explicit = Shape.record(value, "project datatype")[declared]
	local encoded = if explicit ~= nil then explicit else value
	if declared == "Color3" then
		local v = numbers(encoded, 3)
		return engine.datatypes.Color3.new(v[1], v[2], v[3])
	elseif declared == "Vector3" then
		local v = numbers(encoded, 3)
		return engine.datatypes.Vector3.new(v[1], v[2], v[3])
	elseif declared == "Vector2" then
		local v = numbers(encoded, 2)
		return engine.datatypes.Vector2.new(v[1], v[2])
	elseif declared == "CFrame" then
		local makeCFrame = engine.datatypes.CFrame.new
		if explicit == nil then
			local v = numbers(encoded, 12)
			return makeCFrame(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12])
		end
		assert(type(encoded) == "table", "project CFrame requires position and orientation")
		local frame = Shape.record(encoded, "project CFrame")
		local rows, p = frame.orientation, numbers(frame.position, 3)
		assert(type(rows) == "table" and #rows == 3, "project CFrame requires three rows")
		local x, y, z =
			numbers(projectField(rows, 1), 3), numbers(projectField(rows, 2), 3), numbers(projectField(rows, 3), 3)
		return makeCFrame(p[1], p[2], p[3], x[1], x[2], x[3], y[1], y[2], y[3], z[1], z[2], z[3])
	end
	return encoded
end

local function named(engine: Engine, className: string, name: string, parent: Instance): Instance
	local object = engine.newInstance(className, true)
	engine.environment.poke(object, "Name", name)
	object.Parent = parent
	return object
end

local function buildTree<B>(engine: PlaceRuntime.Engine, projectPath: string, deps: TreeDeps<B>): Mounted
	local cache, files, opaque = deps.cache, deps.files, deps.opaque
	local project = decodeProject(deps.host.decodeJson(deps.host.readFile(projectPath)))
	local patterns: { string } = {}
	for _, glob in project.globIgnorePaths or {} do
		patterns[#patterns + 1] = globToPattern(glob)
	end
	local scripts: { Instance } = {}
	local sources: { [Instance]: string } = {}
	local baseDir = Paths.parent(projectPath)

	local function configure(object: Instance, node: ProjectNode)
		local properties, attributes = node["$properties"], node["$attributes"]
		if properties ~= nil then
			for key, value in properties do
				if type(key) ~= "string" then
					continue
				end
				local kind, mtype = engine.surface.memberKind, engine.surface.memberType
				if kind(object.ClassName, key) == "property" then
					engine.environment.poke(object, key, projectValue(engine, mtype(object.ClassName, key), value))
				elseif
					type(value) == "string"
					and kind(object.ClassName, key .. "Content") == "property"
					and mtype(object.ClassName, key .. "Content") == "Content"
				then
					engine.environment.poke(object, key .. "Content", engine.datatypes.Content.fromUri(value))
				end
			end
		end
		if attributes ~= nil then
			for key, value in attributes do
				object:SetAttribute(key, value)
			end
		end
	end

	local function makeScript(className: string, name: string, path: string, parent: Instance): Instance
		local modern = project.emitLegacyScripts == false and className ~= "ModuleScript"
		local object = engine.newInstance(if modern then "Script" else className, true)
		if modern then
			local ctx = if className == "LocalScript" then "Client" else "Server"
			engine.environment.poke(object, "RunContext", engine.datatypes.Enum.RunContext[ctx])
		end
		engine.environment.poke(object, "Name", name)
		object.Parent = parent
		sources[object] = path
		cache.read(path)
		if className ~= "ModuleScript" then
			scripts[#scripts + 1] = object
		end
		return object
	end

	local function mountPath(path: string, name: string, parent: Instance, explicit: boolean?): Instance?
		if explicit ~= true and ignored(path, patterns) or not files.exists(path) then
			return nil
		end
		if files.fileType(path) == "file" then
			local className = scriptClass(string.match(path, "([^/]+)$") or "")
			return if className then makeScript(className, name, path, parent) else nil
		end
		local entries = files.listDirectory(path)
		local container: Instance? = nil
		for _, entry in entries do
			local initClass = if entry.type == "file" then INIT_CLASSES[entry.name] else nil
			if initClass then
				container = makeScript(initClass, name, path .. "/" .. entry.name, parent)
			end
		end
		local directory = container or named(engine, "Folder", name, parent)
		for _, entry in entries do
			local childPath = path .. "/" .. entry.name
			if entry.type == "dir" then
				mountPath(childPath, entry.name, directory)
			elseif string.match(entry.name, "^init%.") == nil then
				local resolved, base = scriptClass(entry.name)
				if resolved and not ignored(childPath, patterns) then
					makeScript(resolved, base or "", childPath, directory)
				end
			end
		end
		return directory
	end

	local function mountNode(node: ProjectNode, name: string, parent: Instance?): Instance
		local object: Instance
		local className, path = node["$className"], node["$path"]
		if path then
			path = Paths.collapse(Paths.join(baseDir, Paths.normalize(path)))
		end
		if parent == nil then
			object = engine.game
		elseif path ~= nil then
			if string.match(path, "%.rbx[m]?[x]?$") ~= nil then
				object = named(engine, "Model", name, parent)
				if opaque ~= nil then
					if opaque.attribute ~= nil then
						object:SetAttribute(opaque.attribute, path)
					end
					if opaque.fill ~= nil then
						opaque.fill(engine, object, path)
					end
				end
			else
				object = mountPath(path, name, parent, true) or named(engine, className or "Folder", name, parent)
			end
		elseif parent == engine.game then
			object = engine.service(className or name)
		else
			object = named(engine, className or "Folder", name, parent)
		end
		configure(object, node)
		for key, value in node do
			if type(key) == "string" and string.sub(key, 1, 1) ~= "$" then
				mountNode(projectNode(value), key, object)
			end
		end
		return object
	end

	mountNode(project.tree, "", nil)
	return { root = engine.game, scripts = scripts, sources = sources }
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
	assert(
		config.finalViewport.x > 0 and config.finalViewport.x < math.huge,
		"final viewport width must be positive and finite"
	)
	assert(
		config.finalViewport.y > 0 and config.finalViewport.y < math.huge,
		"final viewport height must be positive and finite"
	)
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

	local serverNames: { string }, serverScripts: { Instance } = {}, {}
	scriptsUnder(engine.service "ServerScriptService", "Server", true, serverScripts)
	scriptsUnder(workspace, "Server", true, serverScripts)
	scriptsUnder(engine.service "ReplicatedStorage", "Server", false, serverScripts)
	scriptsUnder(replicatedFirst, "Server", false, serverScripts)
	scriptsUnder(engine.service "ServerStorage", "Server", false, serverScripts)
	for _, entry in serverScripts do
		serverNames[#serverNames + 1] = entry:GetFullName()
		runtime.runScript(entry, "server")
	end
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
	for _, entry in firstScripts do
		clientNames[#clientNames + 1] = entry:GetFullName()
		runtime.runScript(entry, "client")
	end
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
	for _, entry in playerLocalScripts do
		clientNames[#clientNames + 1] = entry:GetFullName()
		runtime.runScript(entry, "client")
	end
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
	globToPattern = globToPattern,
	groundSampler = groundSampler,
	scriptClass = scriptClass,
	buildTree = buildTree,
	createCache = PlaceRuntime.createCache,
	createRuntime = createRuntime,
	mountCharacterInput = mountCharacterInput,
	mountTextChat = mountTextChat,
	named = named,
	resolveAlias = PlaceRuntime.resolveAlias,
	run = run,
}
