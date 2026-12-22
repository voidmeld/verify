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

local ANY_DEVICE = "hd_1080"
local SCALING = "viewport-scaling:"

local function positive(n: number): number
	assert(n > 0 and n < math.huge and n % 1 == 0, "viewport requires positive integers")
	return n
end

local function header(seconds: number): string
	return ([[
local simulator = game:GetService("StudioDeviceSimulatorService")
local function bounded(label, work)
	local finished, result, failure = false, nil, nil
	local thread = task.spawn(function()
		local ok, value = pcall(work)
		if ok then result = value else failure = value end
		finished = true
	end)
	local limit = os.clock() + %d
	while not finished and os.clock() < limit do task.wait(0.1) end
	if not finished then
		pcall(task.cancel, thread)
		error("device_emulation_stalled|" .. label, 0)
	end
	if failure ~= nil then error(failure, 0) end
	return result
end
]]):format(positive(seconds))
end

local function check(view: Viewport): string
	return ([[
local camera = workspace.CurrentCamera
local size = if camera then camera.ViewportSize else nil
assert(size and size.X == %d and size.Y == %d, %q .. (if size then tostring(size.X) .. "x" .. tostring(size.Y) else "missing") .. %q)
]]):format(
		positive(view.width),
		positive(view.height),
		("viewport_device_mismatch requested %dx%d observed "):format(view.width, view.height),
		view.hint or ""
	)
end

local function marker(view: Viewport): string
	assert(view.name ~= "" and view.device ~= "", "viewport requires a name and device")
	return ("viewport|%s|%dx%d"):format(view.name, positive(view.width), positive(view.height))
end

local function source(view: Viewport): string
	local reply = marker(view)
	local lines = { header(view.callSeconds or 6), ("local wanted = %q"):format(view.device) }
	local custom = view.create
	if custom then
		assert(custom.Name == view.device, "custom device must match the requested device")
		table.insert(
			lines,
			([[
local ids = bounded("GetDeviceListAsync", function() return simulator:GetDeviceListAsync() end)
if not table.find(ids, wanted) then
	wanted = bounded("CreateDeviceAsync", function()
		return simulator:CreateDeviceAsync({Name = wanted, Width = %d, Height = %d, PixelDensity = %d, ResolutionScale = %d})
	end)
end]]):format(
				positive(custom.Width),
				positive(custom.Height),
				positive(custom.PixelDensity),
				positive(custom.ResolutionScale or 1)
			)
		)
	end
	local function setter(method: string, args: string)
		table.insert(
			lines,
			("bounded(%q, function() simulator:%s(%s) end)\ntask.wait(0.2)"):format(method, method, args)
		)
	end
	setter("SetDeviceAsync", "wanted")
	if view.orientation then
		setter("SetOrientationAsync", ("Enum.ScreenOrientation[%q]"):format(view.orientation))
	end
	if view.scalingMode then
		setter("SetScalingModeAsync", ("Enum.DeviceSimulatorScalingMode[%q]"):format(view.scalingMode))
	end
	if view.deviceResolution then
		assert(
			view.requestWidth == nil and view.requestHeight == nil and custom == nil,
			"a viewport at its device resolution takes no requested size or custom device"
		)
	else
		local across, down = view.width, view.height
		if view.orientation == "Portrait" then
			across, down = down, across
		end
		setter(
			"SetResolutionAsync",
			("%d, %d"):format(positive(view.requestWidth or across), positive(view.requestHeight or down))
		)
	end
	table.insert(
		lines,
		([[
local deadline = os.clock() + %d
repeat
	task.wait(0.1)
	local camera = workspace.CurrentCamera
until (camera and camera.ViewportSize.X == %d and camera.ViewportSize.Y == %d) or os.clock() >= deadline
assert(bounded("GetDeviceAsync", function() return simulator:GetDeviceAsync() end) == wanted, "viewport device did not match")
]]):format(positive(view.settleSeconds or 10), view.width, view.height)
	)
	table.insert(lines, check(view))
	table.insert(lines, ("return %q"):format(reply))
	return table.concat(lines, "\n")
end

local function scaling(view: Viewport): string
	return header(view.callSeconds or 6)
		.. ([[
if bounded("GetDeviceAsync", function() return simulator:GetDeviceAsync() end) == "default" then
	bounded("SetDeviceAsync", function() simulator:SetDeviceAsync(%q) end)
end
local mode = bounded("GetScalingModeAsync", function() return simulator:GetScalingModeAsync() end)
return %q .. mode.Name]]):format(ANY_DEVICE, SCALING)
end

local function scalingMode(reply: string?): string?
	local text = reply or ""
	if string.sub(text, 1, #SCALING) ~= SCALING then
		return nil
	end
	local mode = string.match(text, "^%a+$", #SCALING + 1)
	return mode
end

local function reset(view: Viewport, mode: string?): string
	local lines = { header(view.callSeconds or 6) }
	if mode ~= nil then
		table.insert(
			lines,
			([[
if bounded("GetDeviceAsync", function() return simulator:GetDeviceAsync() end) == "default" then
	bounded("SetDeviceAsync", function() simulator:SetDeviceAsync(%q) end)
end
bounded("SetScalingModeAsync", function() simulator:SetScalingModeAsync(Enum.DeviceSimulatorScalingMode[%q]) end)
task.wait(0.2)]]):format(ANY_DEVICE, mode)
		)
	end
	table.insert(
		lines,
		[[
bounded("StopSimulationAsync", function() simulator:StopSimulationAsync() end)
task.wait(0.2)
return "viewport-reset"]]
	)
	return table.concat(lines, "\n")
end

local function profile(name: string): Viewport
	local named = DeviceProfiles.get(name)
	return {
		name = named.name,
		device = named.device,
		width = named.width,
		height = named.height,
		orientation = named.orientation,
		scalingMode = "ActualResolution",
		deviceResolution = if named.requestWidth == nil then true else nil,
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
