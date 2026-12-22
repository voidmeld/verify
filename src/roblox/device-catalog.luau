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

local TURNED = "Portrait"
local profiles = Facts.profiles

local function build(id: string, profile: Profile, shape: Shape, width: number, height: number): Device
	local notch = shape.notch
	local left, inset = shape.topbar[1], shape.topbar[2]
	return {
		id = id,
		displaySize = profile.displaySize,
		viewport = { width, height },
		preferredInput = profile.preferredInput,
		touch = profile.touch,
		keyboard = profile.keyboard,
		mouse = profile.mouse,
		gamepad = profile.gamepad,
		tenFoot = profile.tenFoot,
		orientation = profile.orientation,
		guiInset = { 0, inset, 0, 0 },
		topbar = { left, 0, width, inset },
		none = { 0 - notch[1], -inset - notch[2], width + notch[3], height - inset + notch[4] },
		coreUI = { 0, 0, width, height - inset },
		device = { 0, -inset, width, height - inset },
	}
end

local function unsupported(message: string): never
	error("unsupported_method: StudioDeviceSimulatorService." .. message, 0)
end

local function shapeOf(id: string, orientation: string?): (Profile, Shape)
	local profile = profiles[id]
	if profile == nil then
		unsupported("SetDeviceAsync has no captured device " .. id)
	end
	local shape = profile.shapes[orientation or profile.orientation or "fixed"]
	if shape == nil then
		unsupported(`SetOrientationAsync has no captured {tostring(orientation)} shape for {id}`)
	end
	return profile, shape
end

local function device(id: string): Device
	local profile, shape = shapeOf(id, nil)
	return build(id, profile, shape, shape.viewport[1], shape.viewport[2])
end

local function oriented(current: Device, orientation: string): Device
	local profile = profiles[current.id]
	if profile == nil or profile.orientation == nil then
		error("StudioDeviceSimulatorService: orientation can only be set on mobile (phone or tablet) devices", 0)
	end
	local _, shape = shapeOf(current.id, orientation)
	local result = build(current.id, profile, shape, shape.viewport[1], shape.viewport[2])
	result.orientation = orientation
	return result
end

local function resized(current: Device, width: number, height: number): Device
	local profile, shape = shapeOf(current.id, current.orientation)
	local trim = shape.trim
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
	local result = build(current.id, profile, shape, width - trim[1], height - trim[2])
	result.orientation = current.orientation
	return result
end

local function desktop(width: number, height: number, displaySize: DisplaySize?): Device
	return {
		id = "desktop",
		displaySize = displaySize or "Medium",
		viewport = { width, height },
		preferredInput = "KeyboardAndMouse",
		touch = false,
		keyboard = true,
		mouse = true,
		gamepad = false,
		tenFoot = false,
		guiInset = { 0, 0, 0, 0 },
		topbar = { 0, 0, width, 0 },
		none = { 0, 0, width, height },
		coreUI = { 0, 0, width, height },
		device = { 0, 0, width, height },
	}
end

local function request(id: string, orientation: string?): { number }?
	local _, shape = shapeOf(id, orientation)
	local trim = shape.trim
	if trim == nil then
		return nil
	end
	local width, height = shape.viewport[1] + trim[1], shape.viewport[2] + trim[2]
	return if orientation == TURNED then { height, width } else { width, height }
end

return { device = device, oriented = oriented, resized = resized, desktop = desktop, request = request }
