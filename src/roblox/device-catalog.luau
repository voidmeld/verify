--!strict

local Facts = require "./device-facts"

export type Area = { number }
export type DisplaySize = "Small" | "Medium" | "Large"
export type Device = {
	id: string,
	displaySize: DisplaySize,
	viewport: { number },
	preferredInput: string,
	touch: boolean,
	keyboard: boolean,
	mouse: boolean,
	gamepad: boolean,
	tenFoot: boolean,
	orientation: string?,
	guiInset: { number },
	topbar: Area,
	none: Area,
	coreUI: Area,
	device: Area,
}
type Shape = Facts.Shape
type Profile = Facts.Profile

local TURNED, profiles = "Portrait", Facts.profiles
local DESKTOP_BASE: Profile = {
	displaySize = "Medium",
	preferredInput = "KeyboardAndMouse",
	touch = false,
	keyboard = true,
	mouse = true,
	gamepad = false,
	tenFoot = false,
	shapes = {},
}
local ZERO_SHAPE: Shape = { viewport = { 0, 0 }, notch = { 0, 0, 0, 0 }, topbar = { 0, 0 } }

local function build(
	id: string,
	p: Profile,
	s: Shape,
	w: number,
	h: number,
	orientation: string?,
	size: DisplaySize?
): Device
	local n, left, inset = s.notch, s.topbar[1], s.topbar[2]
	return {
		id = id,
		displaySize = size or p.displaySize,
		viewport = { w, h },
		preferredInput = p.preferredInput,
		touch = p.touch,
		keyboard = p.keyboard,
		mouse = p.mouse,
		gamepad = p.gamepad,
		tenFoot = p.tenFoot,
		orientation = orientation,
		guiInset = { 0, inset, 0, 0 },
		topbar = { left, 0, w, inset },
		none = { 0 - n[1], -inset - n[2], w + n[3], h - inset + n[4] },
		coreUI = { 0, 0, w, h - inset },
		device = { 0, -inset, w, h - inset },
	}
end

local function shapeOf(id: string, orientation: string?): (Profile, Shape)
	local profile = profiles[id]
	if profile == nil then
		error("unsupported_method: StudioDeviceSimulatorService.SetDeviceAsync has no captured device " .. id, 0)
	end
	local shape = profile.shapes[orientation or profile.orientation or "fixed"]
	if shape == nil then
		error(
			`unsupported_method: StudioDeviceSimulatorService.SetOrientationAsync has no captured {tostring(orientation)} shape for {id}`,
			0
		)
	end
	return profile, shape
end

return {
	device = function(id: string): Device
		local p, s = shapeOf(id, nil)
		return build(id, p, s, s.viewport[1], s.viewport[2], p.orientation)
	end,
	oriented = function(current: Device, orientation: string): Device
		local p = profiles[current.id]
		if p == nil or p.orientation == nil then
			error("StudioDeviceSimulatorService: orientation can only be set on mobile (phone or tablet) devices", 0)
		end
		local _, s = shapeOf(current.id, orientation)
		return build(current.id, p, s, s.viewport[1], s.viewport[2], orientation)
	end,
	resized = function(current: Device, width: number, height: number): Device
		local p, s = shapeOf(current.id, current.orientation)
		local trim = s.trim
		if trim == nil then
			error(
				`unsupported_method: StudioDeviceSimulatorService.SetResolutionAsync has no captured resolution rule for {current.id} {tostring(
					current.orientation
				)}`,
				0
			)
		end
		if current.orientation == TURNED then
			width, height = height, width
		end
		return build(current.id, p, s, width - trim[1], height - trim[2], current.orientation)
	end,
	desktop = function(width: number, height: number, displaySize: DisplaySize?): Device
		return build("desktop", DESKTOP_BASE, ZERO_SHAPE, width, height, nil, displaySize or "Medium")
	end,
	request = function(id: string, orientation: string?): { number }?
		local _, s = shapeOf(id, orientation)
		local trim = s.trim
		if trim == nil then
			return nil
		end
		local w, h = s.viewport[1] + trim[1], s.viewport[2] + trim[2]
		return if orientation == TURNED then { h, w } else { w, h }
	end,
}
