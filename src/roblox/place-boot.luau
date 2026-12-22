--!strict

local PlaceRuntime = require "./place-runtime"
local Paths = require "../core/path"
local Shape = require "../core/shape"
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

export type Opaque = {
	attribute: string?,
	fill: ((engine: PlaceRuntime.Engine, object: Instance, path: string) -> ())?,
}

export type TreeDeps<B = unknown> = {
	cache: Cache<B>,
	host: Host<B>,
	files: Files,
	opaque: Opaque?,
}

export type Viewport = { x: number, y: number }

export type Subject = {
	name: string,
	userId: number,
	jobId: string,
}

export type Identity = {
	universeId: number,
	placeId: number,
	placeVersion: number,
}

export type Stage = "server" | "player" | "client" | "viewport" | "character" | "settled"

export type View = {
	engine: Engine,
	runtime: Runtime,
	player: Instance?,
	playerGui: Instance?,
}

export type Observer = (stage: Stage, view: View) -> ()

export type Attributes = {
	character: string?,
	workspace: string?,
}

export type Config = {
	projectPath: string,
	identity: Identity,
	subject: Subject,
	aliases: { [string]: string },
	firstViewport: Viewport,
	finalViewport: Viewport,
	frames: number?,
	frameSeconds: number?,
	engineProvidedInput: boolean,
	attributes: Attributes?,
	opaque: Opaque?,
	stabilize: ((line: string) -> string)?,
	observe: Observer?,
}

export type Deps<B = unknown> = {
	newEngine: () -> Engine,
	cache: Cache<B>,
	host: Host<B>,
	files: Files,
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

local IMPLICIT_CLASS_NAME = "Folder"
local FRAME_SECONDS = 1 / 60
local DEFAULT_FRAME_BUDGET = 240
local COMMIT_PATTERN = string.rep("%x", 40)
local COMMIT_TOKEN = "<commit>"

local function stabilizeCommit(line: string): string
	return (string.gsub(line, COMMIT_PATTERN, COMMIT_TOKEN))
end

local function globToPattern(glob: string): string
	local pattern = "^"
	local index = 1
	while index <= #glob do
		local char = string.sub(glob, index, index)
		if char == "*" then
			if string.sub(glob, index + 1, index + 1) == "*" then
				pattern ..= ".*"
				index += 2
				if string.sub(glob, index, index) == "/" then
					index += 1
				end
			else
				pattern ..= "[^/]*"
				index += 1
			end
		elseif char == "?" then
			pattern ..= "[^/]"
			index += 1
		elseif string.match(char, "[%^%$%(%)%%%.%[%]%+%-]") ~= nil then
			pattern ..= "%" .. char
			index += 1
		else
			pattern ..= char
			index += 1
		end
	end
	return pattern .. "$"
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
	if module ~= nil then
		return "ModuleScript", module
	end
	return nil, nil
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
	node["$path"] = path
	node["$className"] = className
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
	local ignorePaths = fields.globIgnorePaths
	local paths: { string }? = nil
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
	assert(type(value) == "table", "invalid project datatype component count")
	local entries = value
	assert(#entries == count, "invalid project datatype component count")
	local result: { number } = {}
	for index, component in entries do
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
		end
		if type(value) == "table" then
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
		if explicit == nil then
			local v = numbers(encoded, 12)
			return engine.datatypes.CFrame.new(
				v[1],
				v[2],
				v[3],
				v[4],
				v[5],
				v[6],
				v[7],
				v[8],
				v[9],
				v[10],
				v[11],
				v[12]
			)
		end
		assert(type(encoded) == "table", "project CFrame requires position and orientation")
		local frame = Shape.record(encoded, "project CFrame")
		local rows = frame.orientation
		local p = numbers(frame.position, 3)
		assert(type(frame.orientation) == "table" and #frame.orientation == 3, "project CFrame requires three rows")
		local x, y, z =
			numbers(projectField(rows, 1), 3), numbers(projectField(rows, 2), 3), numbers(projectField(rows, 3), 3)
		return engine.datatypes.CFrame.new(p[1], p[2], p[3], x[1], x[2], x[3], y[1], y[2], y[3], z[1], z[2], z[3])
	end
	return encoded
end

local function buildTree<B>(engine: PlaceRuntime.Engine, projectPath: string, deps: TreeDeps<B>): Mounted
	local cache = deps.cache
	local files = deps.files
	local opaque = deps.opaque
	local project = decodeProject(deps.host.decodeJson(deps.host.readFile(projectPath)))
	local patterns: { string } = {}
	local ignorePaths: { string } = project.globIgnorePaths or {}
	for _, glob in ignorePaths do
		patterns[#patterns + 1] = globToPattern(glob)
	end

	local scripts: { Instance } = {}
	local sources: { [Instance]: string } = {}
	local function configure(object: Instance, node: ProjectNode)
		local properties = node["$properties"]
		if properties ~= nil then
			for key, value in properties do
				if type(key) == "string" and engine.surface.memberKind(object.ClassName, key) == "property" then
					local declared = engine.surface.memberType(object.ClassName, key)
					engine.environment.poke(object, key, projectValue(engine, declared, value))
				elseif
					type(key) == "string"
					and type(value) == "string"
					and engine.surface.memberKind(object.ClassName, key .. "Content") == "property"
					and engine.surface.memberType(object.ClassName, key .. "Content") == "Content"
				then
					engine.environment.poke(object, key .. "Content", engine.datatypes.Content.fromUri(value))
				end
			end
		end
		local attributes = node["$attributes"]
		if attributes ~= nil then
			for key, value in attributes do
				object:SetAttribute(key, value)
			end
		end
	end

	local function attach(object: Instance, parent: Instance, name: string)
		engine.environment.poke(object, "Name", name)
		object.Parent = parent
	end

	local function makeScript(className: string, name: string, path: string, parent: Instance): Instance
		local modern = project.emitLegacyScripts == false and className ~= "ModuleScript"
		local object = engine.newInstance(if modern then "Script" else className, true)
		if modern then
			engine.environment.poke(
				object,
				"RunContext",
				engine.datatypes.Enum.RunContext[if className == "LocalScript" then "Client" else "Server"]
			)
		end
		attach(object, parent, name)
		sources[object] = path
		cache.read(path)
		if className ~= "ModuleScript" then
			scripts[#scripts + 1] = object
		end
		return object
	end

	local function mountPath(path: string, name: string, parent: Instance, explicit: boolean?): Instance?
		if explicit ~= true and ignored(path, patterns) then
			return nil
		end
		if not files.exists(path) then
			return nil
		end
		if files.fileType(path) == "file" then
			local className = scriptClass(string.match(path, "([^/]+)$") or "")
			if className == nil then
				return nil
			end
			return makeScript(className, name, path, parent)
		end
		local entries = files.listDirectory(path)
		local container: Instance? = nil
		for _, entry in entries do
			if entry.type ~= "file" then
				continue
			end
			if entry.name == "init.luau" then
				container = makeScript("ModuleScript", name, path .. "/init.luau", parent)
			elseif entry.name == "init.client.luau" then
				container = makeScript("LocalScript", name, path .. "/init.client.luau", parent)
			elseif entry.name == "init.server.luau" then
				container = makeScript("Script", name, path .. "/init.server.luau", parent)
			end
		end
		if container == nil then
			local folder = engine.newInstance("Folder", true)
			attach(folder, parent, name)
			container = folder
		end
		local directory = container or error "missing mount container"
		for _, entry in entries do
			local childPath = path .. "/" .. entry.name
			if entry.type == "dir" then
				mountPath(childPath, entry.name, directory)
				continue
			end
			if string.match(entry.name, "^init%.") ~= nil then
				continue
			end
			local resolved, base = scriptClass(entry.name)
			if resolved == nil then
				continue
			end
			if ignored(childPath, patterns) then
				continue
			end
			makeScript(resolved, base or "", childPath, directory)
		end
		return container
	end

	local function mountNode(node: ProjectNode, name: string, parent: Instance?): Instance
		local object: Instance
		local className = node["$className"]
		local path = node["$path"]
		if path then
			path = Paths.collapse(Paths.join(Paths.parent(projectPath), Paths.normalize(path)))
		end
		if parent == nil then
			object = engine.game
		elseif path ~= nil then
			if string.match(path, "%.rbx[m]?[x]?$") ~= nil then
				object = engine.newInstance("Model", true)
				attach(object, parent, name)
				if opaque ~= nil then
					if opaque.attribute ~= nil then
						object:SetAttribute(opaque.attribute, path)
					end
					if opaque.fill ~= nil then
						opaque.fill(engine, object, path)
					end
				end
			else
				local mounted = mountPath(path, name, parent, true)
				if mounted ~= nil then
					object = mounted
				else
					object = engine.newInstance(className or IMPLICIT_CLASS_NAME, true)
					attach(object, parent, name)
				end
			end
		elseif className ~= nil then
			if engine.surface.services[className] == true and parent == engine.game then
				object = engine.service(className)
			else
				object = engine.newInstance(className, true)
				attach(object, parent, name)
			end
		else
			object = engine.newInstance("Folder", true)
			attach(object, parent, name)
		end
		configure(object, node)
		for key, value in node do
			if type(key) ~= "string" or string.sub(key, 1, 1) == "$" then
				continue
			end
			mountNode(projectNode(value), key, object)
		end
		return object
	end

	configure(engine.game, project.tree)
	for name, value in project.tree do
		if type(name) ~= "string" or string.sub(name, 1, 1) == "$" then
			continue
		end
		local node = projectNode(value)
		local service = engine.service(if node["$className"] ~= nil then node["$className"] else name)
		configure(service, node)
		for key, value in node do
			if type(key) ~= "string" or string.sub(key, 1, 1) == "$" then
				continue
			end
			mountNode(projectNode(value), key, service)
		end
	end

	return { root = engine.game, scripts = scripts, sources = sources }
end

local function scriptsUnder(container: Instance, context: string, legacy: boolean, out: { Instance })
	for _, child in container:GetChildren() do
		local mode = if child.ClassName == "Script"
			then tostring(child.RunContext):match "([^%.]+)$" or "Legacy"
			else "Legacy"
		local selected = if child.ClassName == "LocalScript"
			then legacy and context == "Client"
			elseif child.ClassName == "Script" then mode == context
				or (legacy and context == "Server" and mode == "Legacy")
			else false
		if selected and child.Disabled ~= true and child.Enabled ~= false then
			out[#out + 1] = child
		end
		scriptsUnder(child, context, legacy, out)
	end
end

local function named(engine: Engine, className: string, name: string, parent: Instance): Instance
	local object = engine.newInstance(className, true)
	engine.environment.poke(object, "Name", name)
	object.Parent = parent
	return object
end

local function mountCharacterInput(engine: Engine, player: Instance)
	local contexts = named(engine, "Folder", "InputContexts", player)
	local character = named(engine, "InputContext", "CharacterContext", contexts)
	named(engine, "InputAction", "MoveAction", character)
	named(engine, "InputAction", "JumpAction", character)
end

local function mountTextChat(engine: Engine)
	local textChat = engine.service "TextChatService"
	if textChat:FindFirstChild "ChatWindowConfiguration" == nil then
		named(engine, "ChatWindowConfiguration", "ChatWindowConfiguration", textChat)
	end
	if textChat:FindFirstChild "ChatInputBarConfiguration" == nil then
		named(engine, "ChatInputBarConfiguration", "ChatInputBarConfiguration", textChat)
	end
	if textChat:FindFirstChild "BubbleChatConfiguration" == nil then
		named(engine, "BubbleChatConfiguration", "BubbleChatConfiguration", textChat)
	end
	if textChat:FindFirstChild "ChannelTabsConfiguration" == nil then
		named(engine, "ChannelTabsConfiguration", "ChannelTabsConfiguration", textChat)
	end
	local channels = textChat:FindFirstChild "TextChannels" or named(engine, "Folder", "TextChannels", textChat)
	if channels:FindFirstChild "RBXGeneral" == nil then
		named(engine, "TextChannel", "RBXGeneral", channels)
	end
end

local function makeCharacter(engine: Engine, name: string): Instance
	local character = engine.newInstance("Model", true)
	engine.environment.poke(character, "Name", name)
	local root = engine.newInstance("Part", true)
	engine.environment.poke(root, "Name", "HumanoidRootPart")
	root.Parent = character
	local head = engine.newInstance("Part", true)
	engine.environment.poke(head, "Name", "Head")
	head.Parent = character
	local humanoid = engine.newInstance("Humanoid", true)
	humanoid.Parent = character
	local animator = engine.newInstance("Animator", true)
	animator.Parent = humanoid
	engine.environment.poke(character, "PrimaryPart", root)
	return character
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
	local mounted = buildTree(engine, config.projectPath, {
		cache = deps.cache,
		host = deps.host,
		files = deps.files,
		opaque = config.opaque,
	})
	local runtime = PlaceRuntime.create(engine, mounted, {
		aliases = config.aliases,
		cache = deps.cache,
		host = deps.host,
	})
	local watcher = config.observe
	local identified: Instance? = nil
	local identifiedGui: Instance? = nil
	local function reachedStage(stage: Stage)
		if watcher == nil then
			return
		end
		watcher(stage, {
			engine = engine,
			runtime = runtime,
			player = identified,
			playerGui = identifiedGui,
		})
	end

	engine.environment.poke(engine.game, "GameId", config.identity.universeId)
	engine.environment.poke(engine.game, "PlaceId", config.identity.placeId)
	engine.environment.poke(engine.game, "JobId", config.subject.jobId)
	engine.environment.poke(engine.game, "PlaceVersion", config.identity.placeVersion)

	local players = engine.service "Players"
	local workspace = engine.service "Workspace"
	local replicatedFirst = engine.service "ReplicatedFirst"
	local serverScriptService = engine.service "ServerScriptService"
	local starterPlayer = engine.service "StarterPlayer"

	local camera = engine.newInstance("Camera", true)
	if config.engineProvidedInput then
		engine.environment.poke(camera, "CameraType", engine.datatypes.Enum.CameraType.Custom)
	end
	engine.environment.poke(camera, "Name", "Camera")
	engine.environment.poke(
		camera,
		"ViewportSize",
		engine.datatypes.Vector2.new(config.firstViewport.x, config.firstViewport.y)
	)
	camera.Parent = workspace
	engine.environment.poke(workspace, "CurrentCamera", camera)

	local terrain = engine.newInstance("Terrain", true)
	engine.environment.poke(terrain, "Name", "Terrain")
	terrain.Parent = workspace
	engine.environment.poke(workspace, "Terrain", terrain)

	local serverNames: { string } = {}
	local serverScripts: { Instance } = {}
	scriptsUnder(serverScriptService, "Server", true, serverScripts)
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
	engine.environment.poke(player, "Name", config.subject.name)
	engine.environment.poke(player, "UserId", config.subject.userId)
	engine.environment.poke(player, "DisplayName", config.subject.name)
	local playerGui = engine.newInstance("PlayerGui", true)
	engine.environment.poke(playerGui, "Name", "PlayerGui")
	playerGui.Parent = player
	local seenRoots: { [string]: boolean } = {}
	playerGui.ChildAdded:Connect(function(child: Instance)
		seenRoots[tostring(child.Name)] = true
	end)
	local playerScripts = engine.newInstance("PlayerScripts", true)
	engine.environment.poke(playerScripts, "Name", "PlayerScripts")
	playerScripts.Parent = player
	local backpack = engine.newInstance("Backpack", true)
	engine.environment.poke(backpack, "Name", "Backpack")
	backpack.Parent = player
	engine.environment.poke(players, "LocalPlayer", player)
	runtime.localPlayer = player
	if config.engineProvidedInput then
		mountCharacterInput(engine, player)
	end
	mountTextChat(engine)
	player.Parent = players
	engine.environment.fire(players, "PlayerAdded", player)

	for _ = 1, 2 do
		runtime.step(frameSeconds)
	end
	identified = player
	identifiedGui = playerGui
	reachedStage "player"

	local clientNames: { string } = {}
	local firstScripts: { Instance } = {}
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

	engine.environment.poke(
		camera,
		"ViewportSize",
		engine.datatypes.Vector2.new(config.finalViewport.x, config.finalViewport.y)
	)

	runtime.step(frameSeconds)
	reachedStage "viewport"

	local loadedCharacter = player.Character
	if loadedCharacter == nil then
		local made = makeCharacter(engine, tostring(player.Name))
		made.Parent = workspace
		engine.environment.poke(player, "Character", made)
		engine.environment.fire(player, "CharacterAdded", made)
		loadedCharacter = made
	end
	local character = engine.environment.assertInstance(loadedCharacter)
	if config.engineProvidedInput then
		local humanoid = character:FindFirstChildOfClass "Humanoid"
		if humanoid ~= nil then
			engine.environment.poke(camera, "CameraSubject", humanoid)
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

	local budget = config.frames or DEFAULT_FRAME_BUDGET
	for _ = 1, budget do
		runtime.step(frameSeconds)
	end

	reachedStage "settled"

	local roots: { string } = {}
	for _, child in playerGui:GetChildren() do
		roots[#roots + 1] = tostring(child.Name)
		seenRoots[tostring(child.Name)] = true
	end
	table.sort(roots)
	local mountedRoots: { string } = {}
	for name in seenRoots do
		mountedRoots[#mountedRoots + 1] = name
	end
	table.sort(mountedRoots)

	local stabilize = config.stabilize or stabilizeCommit
	local lines: { string } = {}
	for _, entry in engine.diagnostics do
		if entry.kind == "error" or entry.kind == "warn" then
			local head = string.match(entry.text, "^([^\n]*)") or entry.text
			lines[#lines + 1] = entry.kind .. " " .. entry.source .. ": " .. stabilize(head)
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

local function createRuntime<B>(engine: Engine, mounted: Mounted, options: PlaceRuntime.Options<B>): Runtime
	return PlaceRuntime.create(engine, mounted, options)
end

return {
	COMMIT_TOKEN = COMMIT_TOKEN,
	FRAME_SECONDS = FRAME_SECONDS,
	stabilizeCommit = stabilizeCommit,
	globToPattern = globToPattern,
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
