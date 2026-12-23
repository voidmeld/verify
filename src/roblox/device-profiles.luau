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
local NAMES: { string } =
	table.freeze { "console", "desktop", "phone_landscape", "phone_portrait", "tablet_landscape", "tablet_portrait" }

local function facts(name: string): (DeviceCatalog.Device, string, string?, boolean)
	local s = SOURCES[name]
	if s == nil then
		error(("unknown device profile %s; use %s"):format(tostring(name), table.concat(NAMES, ", ")), 0)
	end
	local dev = DeviceCatalog.device(s.device)
	return if s.orientation then DeviceCatalog.oriented(dev, s.orientation) else dev,
		s.device,
		s.orientation,
		s.requests == true
end

local function get(name: string): Profile
	local d, id, ori, reqs = facts(name)
	local req = if reqs then DeviceCatalog.request(id, ori) else nil
	return table.freeze {
		name = name,
		device = id,
		orientation = ori,
		width = d.viewport[1],
		height = d.viewport[2],
		requestWidth = if req then req[1] else nil,
		requestHeight = if req then req[2] else nil,
		displaySize = d.displaySize,
		preferredInput = d.preferredInput,
		touch = d.touch,
		keyboard = d.keyboard,
		mouse = d.mouse,
		gamepad = d.gamepad,
		tenFoot = d.tenFoot,
	}
end

return table.freeze {
	NAMES = NAMES,
	get = get,
	fakes = function(name: string, dt: Datatypes.Library): DeviceFakes.Options
		local d = facts(name)
		local inset, topbar = d.guiInset, d.topbar
		return {
			preferredInput = dt.Enum.PreferredInput[d.preferredInput],
			touch = d.touch,
			keyboard = d.keyboard,
			mouse = d.mouse,
			gamepad = d.gamepad,
			topLeft = dt.Vector2.new(inset[1], inset[2]),
			bottomRight = dt.Vector2.new(inset[3], inset[4]),
			topbar = dt.Rect.new(topbar[1], topbar[2], topbar[3], topbar[4]),
		}
	end,
	apply = function(engine: Engine, name: string): Profile
		local profile, env, sim = get(name), engine.environment, engine.service "StudioDeviceSimulatorService"
		env.method(sim, "SetDeviceAsync")(sim, profile.device)
		if profile.orientation ~= nil then
			env.method(sim, "SetOrientationAsync")(sim, engine.datatypes.Enum.ScreenOrientation[profile.orientation])
		end
		return profile
	end,
}
