--!strict

local DeviceCatalog = require "./device-catalog"
local DeviceFakes = require "./device-fakes"
local Datatypes = require "./datatypes"
local Environment = require "./environment-types"

export type Profile = {
	read name: string,
	read device: string,
	read orientation: string?,
	read width: number,
	read height: number,
	read requestWidth: number?,
	read requestHeight: number?,
	read displaySize: DeviceCatalog.DisplaySize,
	read preferredInput: string,
	read touch: boolean,
	read keyboard: boolean,
	read mouse: boolean,
	read gamepad: boolean,
	read tenFoot: boolean,
}
type Engine = {
	environment: Environment.Environment,
	service: (string) -> Environment.Instance,
	datatypes: Datatypes.Library,
}

local SOURCES: { [string]: { device: string, orientation: string?, requests: boolean? } } = {
	phone_portrait = { device = "iphone_14", orientation = "Portrait" },
	phone_landscape = { device = "iphone_14", orientation = "LandscapeLeft" },
	tablet_portrait = { device = "ipad_10th_generation", orientation = "Portrait" },
	tablet_landscape = { device = "ipad_10th_generation", orientation = "LandscapeLeft" },
	desktop = { device = "hd_1080", requests = true },
	console = { device = "xbox", requests = true },
}
local NAMES: { string } = {}
for name in SOURCES do
	table.insert(NAMES, name)
end
table.sort(NAMES)
table.freeze(NAMES)

local function facts(name: string): (DeviceCatalog.Device, string, string?, boolean)
	local source = SOURCES[name]
	if source == nil then
		error(("unknown device profile %s; use %s"):format(tostring(name), table.concat(NAMES, ", ")), 0)
	end
	local device = DeviceCatalog.device(source.device)
	if source.orientation ~= nil then
		device = DeviceCatalog.oriented(device, source.orientation)
	end
	return device, source.device, source.orientation, source.requests == true
end

local function get(name: string): Profile
	local device, id, orientation, requests = facts(name)
	local request = if requests then DeviceCatalog.request(id, orientation) else nil
	return table.freeze {
		name = name,
		device = id,
		orientation = orientation,
		width = device.viewport[1],
		height = device.viewport[2],
		requestWidth = if request then request[1] else nil,
		requestHeight = if request then request[2] else nil,
		displaySize = device.displaySize,
		preferredInput = device.preferredInput,
		touch = device.touch,
		keyboard = device.keyboard,
		mouse = device.mouse,
		gamepad = device.gamepad,
		tenFoot = device.tenFoot,
	}
end

local function fakes(name: string, datatypes: Datatypes.Library): DeviceFakes.Options
	local device = facts(name)
	local inset, topbar = device.guiInset, device.topbar
	return {
		preferredInput = datatypes.Enum.PreferredInput[device.preferredInput],
		touch = device.touch,
		keyboard = device.keyboard,
		mouse = device.mouse,
		gamepad = device.gamepad,
		topLeft = datatypes.Vector2.new(inset[1], inset[2]),
		bottomRight = datatypes.Vector2.new(inset[3], inset[4]),
		topbar = datatypes.Rect.new(topbar[1], topbar[2], topbar[3], topbar[4]),
	}
end

local function apply(engine: Engine, name: string): Profile
	local profile = get(name)
	local environment = engine.environment
	local simulator = engine.service "StudioDeviceSimulatorService"
	environment.method(simulator, "SetDeviceAsync")(simulator, profile.device)
	if profile.orientation ~= nil then
		environment.method(simulator, "SetOrientationAsync")(
			simulator,
			engine.datatypes.Enum.ScreenOrientation[profile.orientation]
		)
	end
	return profile
end

return table.freeze { NAMES = NAMES, get = get, fakes = fakes, apply = apply }
