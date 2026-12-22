--!strict

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"

export type Options = {
	clients: { Roblox.MultiplayerSubject }?,
	network: Roblox.MultiplayerNetwork?,
	seed: number?,
	aliases: { [string]: string }?,
	streaming: "everything"?,
	layoutEachFrame: boolean?,
	engineProvidedInput: boolean?,
	settleSeconds: number?,
	keepLines: boolean?,
	observe: ((stage: string, view: { actor: string }) -> ())?,
}
type Tree = { [string]: unknown }

local SERVICES: { [string]: string } = {
	server = "ServerScriptService",
	shared = "ReplicatedStorage",
	first = "ReplicatedFirst",
	gui = "StarterGui",
	pack = "StarterPack",
	workspace = "Workspace",
	storage = "ServerStorage",
}

local function boot(
	own: (() -> ()) -> (),
	sources: { [string]: string },
	options: Options?,
	extra: Tree?,
	extraFiles: { [string]: string }?
): Roblox.MultiplayerPlace
	local settings: Options = options or {}
	local base = Lute.fixture.host
	local files: { [string]: string } = table.clone(sources)
	local additionalFiles: { [string]: string } = extraFiles or {}
	for path, source in additionalFiles do
		files[path] = source
	end
	local root: Tree = { ["$className"] = "DataModel" }
	local starterPlayer: Tree = { ["$className"] = "StarterPlayer" }
	local playerScripts: Tree = { ["$className"] = "StarterPlayerScripts" }
	local characterScripts: Tree = { ["$className"] = "StarterCharacterScripts" }
	local services: { [string]: Tree } = {}
	for path in sources do
		local place, name = string.match(path, "^([^/]+)/([^%.]+)")
		assert(place ~= nil and name ~= nil, "fixture sources need a container and a name: " .. path)
		local node = { ["$path"] = path }
		if place == "client" then
			playerScripts[name] = node
		elseif place == "character" then
			characterScripts[name] = node
		else
			local service = SERVICES[place]
			assert(service ~= nil, "unknown fixture container " .. place)
			local container = services[service] or { ["$className"] = service }
			services[service] = container
			container[name] = node
		end
	end
	starterPlayer.StarterPlayerScripts = playerScripts
	starterPlayer.StarterCharacterScripts = characterScripts
	root.StarterPlayer = starterPlayer
	for service, container in services do
		root[service] = container
	end
	local additions: Tree = extra or {}
	for name, node in additions do
		local existing = services[name]
		if existing and type(node) == "table" then
			for key, value in node do
				assert(type(key) == "string")
				existing[key] = value
			end
		else
			root[name] = node
		end
	end
	files["place.project.json"] = Lute.encode { name = "MultiplayerPlace", tree = root }
	local host: Lute.FixturePlaceHost = {
		readFile = function(path: string): string
			return files[path] or base.readFile(path)
		end,
		compile = base.compile,
		load = base.load,
		encodeJson = base.encodeJson,
		decodeJson = base.decodeJson,
	}
	local place = Roblox.bootMultiplayerPlace({
		projectPath = "place.project.json",
		identity = { universeId = 0, placeId = 0, placeVersion = 0 },
		aliases = settings.aliases or {},
		clients = settings.clients or { { name = "Ada", userId = 1 }, { name = "Bo", userId = 2 } },
		network = settings.network,
		seed = settings.seed,
		streaming = settings.streaming,
		layoutEachFrame = settings.layoutEachFrame,
		settleSeconds = settings.settleSeconds,
		engineProvidedInput = settings.engineProvidedInput == true,
		observe = settings.observe,
	}, {
		newBridge = function(bridgeOptions)
			return Lute.fixture.bridge(nil, bridgeOptions)
		end,
		cache = Roblox.createPlaceCache(host),
		host = host,
		files = {
			exists = function(path: string): boolean
				return files[path] ~= nil or Lute.fixture.files.exists(path)
			end,
			fileType = function(path: string): string
				return if files[path] ~= nil then "file" else Lute.fixture.files.fileType(path)
			end,
			listDirectory = Lute.fixture.files.listDirectory,
		},
	})
	own(place.close)
	if settings.keepLines ~= true then
		local lines = place.lines()
		assert(#lines == 0, table.concat(lines, "\n"))
	end
	return place
end

return boot
