--!strict

local Lute = require "../../src/lute"
local Scenario = require "../../src/scenario"

export type Gallery = {
	read id: string,
	read seconds: number,
	read profiles: { string },
	read hours: { number },
	read route: Scenario.Route<number>,
	read checkpoints: { string },
	read clips: { Lute.ScenarioClip },
	read observers: { Lute.ScenarioObserver },
	read checks: Scenario.DeclaredChecks,
}

local WATCH_STEPS = [[
workspace:SetAttribute("LargestStep", 0)
local last = workspace:GetAttribute("VisitorPosition")
workspace:GetAttributeChangedSignal("VisitorPosition"):Connect(function()
	local here = workspace:GetAttribute("VisitorPosition")
	workspace:SetAttribute("LargestStep", math.max(workspace:GetAttribute("LargestStep"), math.abs(here - last)))
	last = here
end)
return "watching"]]

local READ_WELCOME = [[
local visitor = game:GetService("Players"):GetPlayers()[1]
return if visitor ~= nil and visitor:GetAttribute("Welcomed") ~= nil then "1" else "0"]]

local gallery: Gallery = {
	id = "gallery-tour",
	seconds = 120,
	profiles = { "desktop", "phone_portrait" },
	hours = { 13, 22 },
	route = Scenario.route.define {
		{ name = "entrance", point = 12, checkpoint = "entrance" },
		{ name = "hall", point = 30 },
		{ name = "display", point = 44, checkpoint = "display" },
	},
	checkpoints = { "entrance", "display" },
	clips = { { from = "entrance", to = "display", name = "tour", leadSeconds = 0.5, tailSeconds = 0.5 } },
	observers = {
		{ name = "steps", install = WATCH_STEPS, read = 'return tostring(workspace:GetAttribute("LargestStep"))' },
		{ name = "welcome", context = "Server", read = READ_WELCOME },
		{ name = "clock", at = "display", read = 'return tostring(game:GetService("Lighting").ClockTime)' },
	},
	checks = Scenario.checks.define {
		limits = {
			visitor_arrives_everywhere = {
				arrivalStuds = { max = 1.5, count = 3 },
				legSeconds = { max = 10, count = 3 },
			},
			visitor_never_jumps = { largestStep = { min = 0.01, max = 2 } },
			visitor_is_welcomed_by_the_server = { welcomed = { min = 1 } },
			tour_takes_a_sensible_time = { tourSeconds = { min = 1, max = 30 } },
			frames_keep_their_contrast = { frameContrast = { min = 2, count = 2 } },
		},
		reported = { "every_hold_was_captured", "lamps_follow_the_hour" },
	},
}

return table.freeze(gallery)
