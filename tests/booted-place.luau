--!strict

local Lute = require "../src/lute"
local Overlay = require "../examples/multiplayer-place/overlay"
local Roblox = require "../src/roblox"

return function(
	own: (() -> ()) -> (),
	sources: { [string]: string }?,
	tree: { [string]: unknown }?
): Roblox.PlaceBootView
	local files: { [string]: string } = table.clone(sources or {})
	local root: { [string]: unknown } = table.clone(tree or {})
	root["$className"] = "DataModel"
	files["place.project.json"] = Lute.encode { name = "BootedPlace", tree = root }
	local overlay = Overlay(files)
	local host = overlay.host
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local report = Roblox.bootPlace({
		projectPath = "place.project.json",
		identity = { universeId = 0, placeId = 0, placeVersion = 0 },
		subject = { name = "Runner", userId = 4, jobId = "booted-place" },
		aliases = {},
		firstViewport = { x = 800, y = 600 },
		finalViewport = { x = 800, y = 600 },
		frames = 1,
		engineProvidedInput = false,
	}, {
		newEngine = bridge.placeEngine,
		host = host,
		cache = Roblox.createPlaceCache(host),
		files = overlay.files,
	})
	own(function()
		for index = #report.runtime.closeHandlers, 1, -1 do
			report.runtime.closeHandlers[index]()
		end
	end)
	assert(#report.lines == 0, table.concat(report.lines, "\n"))
	return { engine = report.engine, runtime = report.runtime, player = report.player, playerGui = report.playerGui }
end
