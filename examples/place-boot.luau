--!strict

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"

local bridge = Lute.fixture.bridge()
local host = Lute.fixture.host

local boot = Roblox.bootPlace({
	projectPath = "examples/place-boot/default.project.json",
	identity = { universeId = 0, placeId = 0, placeVersion = 0 },
	subject = { name = "Visitor", userId = 7, jobId = "place-boot-example" },
	aliases = {},
	firstViewport = { x = 1280, y = 720 },
	finalViewport = { x = 1280, y = 720 },
	frames = 4,
	engineProvidedInput = false,
	observe = function(stage, view)
		print("stage " .. stage .. (if view.player then " with " .. tostring(view.player.Name) else ""))
	end,
}, {
	newEngine = bridge.placeEngine,
	host = host,
	cache = Roblox.createPlaceCache(host),
	files = Lute.fixture.files,
})

local ok, failure = pcall(function()
	assert(#boot.lines == 0, "boot diagnostics:\n" .. table.concat(boot.lines, "\n"))
	assert(table.find(boot.roots, "Hud") ~= nil, "the client script did not mount its interface")
	local hud = assert(boot.playerGui:FindFirstChild "Hud", "missing Hud")
	local label = assert(hud:FindFirstChild "Welcome", "missing label")
	assert(label.Text == "Welcome, Visitor", "unexpected label text")

	boot.step()
	assert(boot.player:GetAttribute "Welcomed" == "Welcome, Visitor", "the server did not receive the client event")
end)

for index = #boot.runtime.closeHandlers, 1, -1 do
	boot.runtime.closeHandlers[index]()
end
bridge.close()
if not ok then
	error(tostring(failure), 0)
end

print("server scripts: " .. table.concat(boot.serverScripts, ", "))
print("client scripts: " .. table.concat(boot.clientScripts, ", "))
print("interface roots: " .. table.concat(boot.roots, ", "))
print "place boot passed in the simulator; it proves no native rendering, input or replication"
