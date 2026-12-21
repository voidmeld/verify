--!strict

local Scenario = require "../src/scenario"

local Player = Scenario.player

local function openExhibit(
	device: Scenario.Device,
	clock: Scenario.Clock,
	walkTo: (string) -> (number, string),
	face: (string) -> boolean,
	findControl: () -> { x: number, y: number }?
): boolean
	local reached = Player.walk({ "entrance", "display" }, walkTo)
	if not reached then
		return false
	end
	local opened = Player.act("display", face, function()
		Player.keyboard(device, "E", clock, 0.05)
	end)
	if not opened then
		return false
	end
	local control = Player.waitForControl(findControl, 2, 0.05, clock)
	if not control then
		return false
	end
	Player.tap(device, control.x, control.y, clock, 0.05)
	return true
end

return openExhibit
