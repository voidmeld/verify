--!strict

local Core = require "../../src/core"
local Lute = require "../../src/lute"
local Roblox = require "../../src/roblox"

local MODULES = 'game:GetService("ReplicatedStorage"):WaitForChild("VerifyModules")'
local EXAMPLE = MODULES .. '.examples["multiplayer-place"]'
local SOURCES: { [string]: string } = {
	["world.server.luau"] = "require(" .. EXAMPLE .. ".world)(script)",
	["runner.server.luau"] = ([[
local Entry = require(%s.src.roblox["case-entry"])
local factory = require(%s.entry)
local report = Instance.new("StringValue")
report.Name = "Report"
report.Value = game:GetService("HttpService"):JSONEncode(Entry.run(factory, "simulator"))
report.Parent = game:GetService("ServerStorage")
]]):format(MODULES, EXAMPLE),
	["client.client.luau"] = "require(" .. EXAMPLE .. ".client)(script)",
}

return function(): Core.Report
	local base = Lute.fixture.host
	local files: { [string]: string } = table.clone(SOURCES)
	files["place.project.json"] = Lute.encode {
		name = "MultiplayerPlace",
		tree = {
			["$className"] = "DataModel",
			ReplicatedStorage = {
				["$className"] = "ReplicatedStorage",
				VerifyModules = {
					["$className"] = "Folder",
					src = {
						["$className"] = "Folder",
						core = { ["$path"] = "src/core" },
						roblox = { ["$path"] = "src/roblox" },
					},
					examples = {
						["$className"] = "Folder",
						["multiplayer-place"] = { ["$path"] = "examples/multiplayer-place" },
					},
				},
			},
			ServerScriptService = {
				["$className"] = "ServerScriptService",
				VerifyWorld = { ["$path"] = "world.server.luau" },
				VerifyRunner = { ["$path"] = "runner.server.luau" },
			},
			StarterPlayer = {
				["$className"] = "StarterPlayer",
				StarterPlayerScripts = {
					["$className"] = "StarterPlayerScripts",
					VerifyClient = { ["$path"] = "client.client.luau" },
				},
			},
		},
	}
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
		aliases = {},
		engineProvidedInput = false,
		clients = {
			{ name = "Player1", userId = -1 },
			{ name = "Player2", userId = -2, device = "phone_landscape" },
		},
	}, {
		newBridge = function(options)
			return Lute.fixture.bridge(nil, options)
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
	local ok, result = pcall(function(): Core.Report
		local storage = place.server.engine.service "ServerStorage"
		local deadline = place.now() + 120
		while storage:FindFirstChild "Report" == nil do
			assert(
				place.now() < deadline,
				"the simulated place reported nothing:\n" .. table.concat(place.lines(), "\n")
			)
			place.step()
		end
		local text = assert(storage:FindFirstChild "Report").Value
		assert(type(text) == "string")
		return Core.decode(Lute.parse(text))
	end)
	local lines = place.lines()
	place.close()
	if ok and result.failed > 0 and #lines > 0 then
		print(table.concat(lines, "\n"))
	end
	if not ok then
		error(result, 0)
	end
	return result
end
