--!strict
local Datatypes = require "./datatypes"
local DeviceCatalog = require "./device-catalog"
local Environment = require "./environment"
local EnumTypes = require "./datatypes/enum"
local Types = require "./place-types"
local VectorTypes = require "./datatypes/vector"

type Instance = Environment.Instance
type Property = { o: Instance, k: string, v: unknown }

local function create(eng: Types.Engine, client: Types.Client?)
	local env, Enum = eng.environment, eng.datatypes.Enum
	local win = if client then DeviceCatalog.desktop(client.viewport.x, client.viewport.y, client.displaySize) else nil
	local cur: DeviceCatalog.Device?, prior: { Property }? = nil, nil
	local scaleMode: unknown = Enum.DeviceSimulatorScalingMode.ScaleToPhysicalSize
	local function dev(api: string): DeviceCatalog.Device
		if cur == nil then
			error("unsupported_method: " .. api .. " needs a client device", 0)
		end
		return cur
	end
	local function rectOf(v: DeviceCatalog.Area): unknown
		return eng.datatypes.Rect.new(v[1], v[2], v[3], v[4])
	end
	local function applyDev(e: DeviceCatalog.Device, save: { Property }?)
		local gui, inp, cam =
			eng.service "GuiService",
			eng.service "UserInputService",
			eng.service("Workspace"):FindFirstChildOfClass "Camera"
		local function set(o: Instance, k: string, v: unknown)
			if save then
				local old = env.propertyOf(o, k)
				save[#save + 1] = { o = o, k = k, v = if old ~= nil then old else v }
			else
				env.poke(o, k, v)
			end
		end
		set(gui, "ViewportDisplaySize", Enum.DisplaySize[e.displaySize])
		set(inp, "PreferredInput", Enum.PreferredInput[e.preferredInput])
		set(inp, "TouchEnabled", e.touch)
		set(inp, "KeyboardEnabled", e.keyboard)
		set(inp, "MouseEnabled", e.mouse)
		set(inp, "GamepadEnabled", e.gamepad)
		set(gui, "TopbarInset", rectOf(e.topbar))
		if cam then
			set(cam, "ViewportSize", eng.datatypes.Vector2.new(e.viewport[1], e.viewport[2]))
		end
	end
	local function simulate(e: DeviceCatalog.Device)
		if win == nil and prior == nil then
			local cam = eng.service("Workspace"):FindFirstChildOfClass "Camera"
			local sz = if cam then env.propertyOf(cam, "ViewportSize") else nil
			local w, h = e.viewport[1], e.viewport[2]
			if sz ~= nil then
				local v = VectorTypes.expect2(sz, 1)
				w, h = v.X, v.Y
			end
			prior = {}
			applyDev(DeviceCatalog.desktop(w, h), prior)
		end
		cur = e
		applyDev(e)
	end
	local function stop()
		cur = win
		if win then
			applyDev(win)
		elseif prior then
			for _, f in prior do
				env.poke(f.o, f.k, f.v)
			end
			prior = nil
		end
	end
	stop()
	local function safeArea(a: DeviceCatalog.Device, m: unknown): DeviceCatalog.Area
		local ins = Enum.ScreenInsets
		return if m == ins.None
			then a.none
			elseif m == ins.DeviceSafeInsets then a.device
			elseif m == ins.TopbarSafeInsets then {
				a.topbar[1],
				a.topbar[2] - a.guiInset[2],
				a.topbar[3],
				a.topbar[4] - a.guiInset[2],
			}
			else a.coreUI
	end
	local function enumFrom(fam: EnumTypes.EnumFamily, label: string, val: unknown): (string, EnumTypes.EnumItem)
		local name = string.match(tostring(val), "([^%.]+)$")
		local item = if name then fam:FromName(name) else nil
		if name == nil or item == nil then
			error("Unable to cast string to " .. label, 0)
		end
		return name, item
	end

	local methods: { [string]: { [string]: unknown } } = {
		GuiService = {
			IsTenFootInterface = function(): boolean
				return dev("GuiService.IsTenFootInterface").tenFoot
			end,
			GetGuiInset = function(): (unknown, unknown)
				local i = dev("GuiService.GetGuiInset").guiInset
				return eng.datatypes.Vector2.new(i[1], i[2]), eng.datatypes.Vector2.new(i[3], i[4])
			end,
			GetInsetArea = function(_s: Instance, ins: Datatypes.EnumMember): unknown
				return rectOf(safeArea(dev "GuiService.GetInsetArea", ins))
			end,
		},
		StudioDeviceSimulatorService = {
			SetDeviceAsync = function(_s: Instance, id: string)
				if id == "default" then
					stop()
				else
					simulate(DeviceCatalog.device(id))
				end
			end,
			SetOrientationAsync = function(_s: Instance, o: unknown)
				local name = enumFrom(Enum.ScreenOrientation, "ScreenOrientation", o)
				simulate(DeviceCatalog.oriented(dev "StudioDeviceSimulatorService.SetOrientationAsync", name))
			end,
			GetDeviceAsync = function(): string
				return if cur == nil or cur == win then "default" else cur.id
			end,
			GetOrientationAsync = function(): unknown
				return Enum.ScreenOrientation:FromName(
					dev("StudioDeviceSimulatorService.GetOrientationAsync").orientation or "LandscapeLeft"
				)
			end,
			SetResolutionAsync = function(_s: Instance, w: number, h: number)
				simulate(DeviceCatalog.resized(dev "StudioDeviceSimulatorService.SetResolutionAsync", w, h))
			end,
			SetScalingModeAsync = function(_s: Instance, m: unknown)
				dev "StudioDeviceSimulatorService.SetScalingModeAsync"
				local _, item = enumFrom(Enum.DeviceSimulatorScalingMode, "DeviceSimulatorScalingMode", m)
				scaleMode = item
			end,
			GetScalingModeAsync = function(): unknown
				dev "StudioDeviceSimulatorService.GetScalingModeAsync"
				return scaleMode
			end,
			StopSimulationAsync = stop,
		},
	}
	return { current = dev, safeArea = safeArea, methods = methods }
end

return { create = create }
