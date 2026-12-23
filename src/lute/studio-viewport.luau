--!strict

local DeviceProfiles = require "../roblox/device-profiles"

export type CustomDevice = {
	read Name: string,
	read Width: number,
	read Height: number,
	read PixelDensity: number,
	read ResolutionScale: number?,
}
export type Viewport = {
	name: string,
	device: string,
	width: number,
	height: number,
	requestWidth: number?,
	requestHeight: number?,
	orientation: string?,
	scalingMode: string?,
	deviceResolution: boolean?,
	create: CustomDevice?,
	callSeconds: number?,
	settleSeconds: number?,
	hint: string?,
}

local SCALING = "viewport-scaling:"
local ENSURE_DEVICE =
	'if bounded("GetDeviceAsync", function() return simulator:GetDeviceAsync() end) == "default" then bounded("SetDeviceAsync", function() simulator:SetDeviceAsync("hd_1080") end) end'

local function pos(n: number): number
	assert(n > 0 and n < math.huge and n % 1 == 0, "viewport requires positive integers")
	return n
end

local function header(seconds: number): string
	return ('local simulator = game:GetService("StudioDeviceSimulatorService")\nlocal function bounded(label, work) local finished, result, failure = false, nil, nil local thread = task.spawn(function() local ok, value = pcall(work) if ok then result = value else failure = value end finished = true end) local limit = os.clock() + %d while not finished and os.clock() < limit do task.wait(0.1) end if not finished then pcall(task.cancel, thread) error("device_emulation_stalled|" .. label, 0) end if failure ~= nil then error(failure, 0) end return result end'):format(
		pos(seconds)
	)
end

local function check(view: Viewport): string
	local msg = ("viewport_device_mismatch requested %dx%d observed "):format(view.width, view.height)
	return ('local camera = workspace.CurrentCamera local size = if camera then camera.ViewportSize else nil assert(size and size.X == %d and size.Y == %d, %q .. (if size then tostring(size.X) .. "x" .. tostring(size.Y) else "missing") .. %q)'):format(
		pos(view.width),
		pos(view.height),
		msg,
		view.hint or ""
	)
end

local function marker(view: Viewport): string
	assert(view.name ~= "" and view.device ~= "", "viewport requires a name and device")
	return ("viewport|%s|%dx%d"):format(view.name, pos(view.width), pos(view.height))
end

local function source(view: Viewport): string
	local reply, custom = marker(view), view.create
	local lines = { header(view.callSeconds or 6), ("local wanted = %q"):format(view.device) }
	if custom then
		assert(custom.Name == view.device, "custom device must match the requested device")
		local fmt =
			'local ids = bounded("GetDeviceListAsync", function() return simulator:GetDeviceListAsync() end) if not table.find(ids, wanted) then wanted = bounded("CreateDeviceAsync", function() return simulator:CreateDeviceAsync({Name = wanted, Width = %d, Height = %d, PixelDensity = %d, ResolutionScale = %d}) end) end'
		table.insert(
			lines,
			fmt:format(
				pos(custom.Width),
				pos(custom.Height),
				pos(custom.PixelDensity),
				pos(custom.ResolutionScale or 1)
			)
		)
	end
	local function set(m: string, args: string)
		table.insert(lines, ("bounded(%q, function() simulator:%s(%s) end) task.wait(0.2)"):format(m, m, args))
	end
	set("SetDeviceAsync", "wanted")
	if view.orientation then
		set("SetOrientationAsync", ("Enum.ScreenOrientation[%q]"):format(view.orientation))
	end
	if view.scalingMode then
		set("SetScalingModeAsync", ("Enum.DeviceSimulatorScalingMode[%q]"):format(view.scalingMode))
	end
	if view.deviceResolution then
		assert(
			view.requestWidth == nil and view.requestHeight == nil and custom == nil,
			"a viewport at its device resolution takes no requested size or custom device"
		)
	else
		local w, h = view.width, view.height
		if view.orientation == "Portrait" then
			w, h = h, w
		end
		set("SetResolutionAsync", ("%d, %d"):format(pos(view.requestWidth or w), pos(view.requestHeight or h)))
	end
	local settle =
		'local deadline = os.clock() + %d repeat task.wait(0.1) local camera = workspace.CurrentCamera until (camera and camera.ViewportSize.X == %d and camera.ViewportSize.Y == %d) or os.clock() >= deadline assert(bounded("GetDeviceAsync", function() return simulator:GetDeviceAsync() end) == wanted, "viewport device did not match")'
	table.insert(lines, settle:format(pos(view.settleSeconds or 10), view.width, view.height))
	table.insert(lines, check(view))
	table.insert(lines, ("return %q"):format(reply))
	return table.concat(lines, "\n")
end

local function scaling(view: Viewport): string
	return ('%s\n%s\nlocal mode = bounded("GetScalingModeAsync", function() return simulator:GetScalingModeAsync() end) return %q .. mode.Name'):format(
		header(view.callSeconds or 6),
		ENSURE_DEVICE,
		SCALING
	)
end

local function scalingMode(reply: string?): string?
	local text = reply or ""
	return if string.sub(text, 1, #SCALING) == SCALING then string.match(text, "^%a+$", #SCALING + 1) else nil
end

local function reset(view: Viewport, mode: string?): string
	local restore = if mode ~= nil
		then ('\n%s\nbounded("SetScalingModeAsync", function() simulator:SetScalingModeAsync(Enum.DeviceSimulatorScalingMode[%q]) end) task.wait(0.2)'):format(
			ENSURE_DEVICE,
			mode
		)
		else ""
	return header(view.callSeconds or 6)
		.. restore
		.. '\nbounded("StopSimulationAsync", function() simulator:StopSimulationAsync() end) task.wait(0.2) return "viewport-reset"'
end

local function profile(name: string): Viewport
	local n = DeviceProfiles.get(name)
	return {
		name = n.name,
		device = n.device,
		width = n.width,
		height = n.height,
		orientation = n.orientation,
		scalingMode = "ActualResolution",
		deviceResolution = if n.requestWidth == nil then true else nil,
	}
end

return {
	source = source,
	check = check,
	scaling = scaling,
	scalingMode = scalingMode,
	reset = reset,
	marker = marker,
	profile = profile,
	PROFILES = DeviceProfiles.NAMES,
}
