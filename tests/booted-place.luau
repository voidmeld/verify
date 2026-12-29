--!strict

local F = require "./lib/place-fixture"
local Roblox = require "../src/roblox"

return function(own: F.Own, sources: { [string]: string }?, tree: { [string]: unknown }?): Roblox.PlaceBootView
	local report = F.boot(own, sources, tree, { frames = 1, name = "BootedPlace" })
	assert(#report.lines == 0, table.concat(report.lines, "\n"))
	return { engine = report.engine, runtime = report.runtime, player = report.player, playerGui = report.playerGui }
end
