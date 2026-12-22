--!strict

return [==[
local simulator = game:GetService("StudioDeviceSimulatorService")
local gui, input = game:GetService("GuiService"), game:GetService("UserInputService")
local function viewport()
 local camera = workspace.CurrentCamera
 local size = if camera then camera.ViewportSize else Vector2.zero
 return {size.X, size.Y}
end
local function settle(quiet)
 local began = os.clock()
 local last, since = "", began
 repeat
  task.wait(0.05)
  local seen = table.concat(viewport(), "x") .. input.PreferredInput.Name .. tostring(input.GamepadEnabled) .. tostring(input.TouchEnabled)
  if seen ~= last then last, since = seen, os.clock() end
 until os.clock() - since >= quiet or os.clock() - began >= 15
end
local function answer(name, ...)
 local ok, value = pcall(function(...) return simulator[name](simulator, ...) end, ...)
 return if ok then value else nil
end
local function named(value) return if value == nil then nil else value.Name end
local function area(mode)
 local rect = gui:GetInsetArea(Enum.ScreenInsets[mode])
 return {rect.Min.X, rect.Min.Y, rect.Max.X, rect.Max.Y}
end
local function screen(mode)
 local layer, frame = Instance.new("ScreenGui"), Instance.new("Frame")
 layer.ScreenInsets, frame.Size = Enum.ScreenInsets[mode], UDim2.fromScale(1, 1)
 frame.Parent = layer
 layer.Parent = game.Players.LocalPlayer:WaitForChild("PlayerGui")
 return function()
  local at, size = frame.AbsolutePosition, frame.AbsoluteSize
  layer:Destroy()
  return {at.X, at.Y, size.X, size.Y}
 end
end
local MODES = {"None", "CoreUISafeInsets", "DeviceSafeInsets", "TopbarSafeInsets"}
local function facts()
 if not isClient then return {viewport = viewport()} end
 local topLeft, bottomRight = gui:GetGuiInset()
 local topbar = gui.TopbarInset
 local screens, areas, placed = {}, {}, {}
 for _, mode in MODES do screens[mode] = screen(mode) end
 task.wait(0.1)
 for _, mode in MODES do areas[mode], placed[mode] = area(mode), screens[mode]() end
 local resolution = answer("GetResolutionAsync")
 return {
  viewport = viewport(),
  guiInset = {topLeft.X, topLeft.Y, bottomRight.X, bottomRight.Y},
  topbar = {topbar.Min.X, topbar.Min.Y, topbar.Max.X, topbar.Max.Y},
  areas = areas,
  screens = placed,
  displaySize = gui.ViewportDisplaySize.Name,
  preferredInput = input.PreferredInput.Name,
  touch = input.TouchEnabled,
  keyboard = input.KeyboardEnabled,
  mouse = input.MouseEnabled,
  gamepad = input.GamepadEnabled,
  tenFoot = gui:IsTenFootInterface(),
  resolution = if resolution then {resolution.X, resolution.Y} else nil,
  pixelDensity = answer("GetPixelDensityAsync"),
  scalingMode = named(answer("GetScalingModeAsync")),
 }
end
local previous = nil
local function select(orientation)
 simulator:StopSimulationAsync()
 if isClient then settle(1) end
 simulator:SetDeviceAsync(deviceId)
 previous = previous or simulator:GetScalingModeAsync()
 simulator:SetScalingModeAsync(Enum.DeviceSimulatorScalingMode.ActualResolution)
 if orientation then simulator:SetOrientationAsync(Enum.ScreenOrientation[orientation]) end
 settle(if isClient then 2 else 0.75)
end
if deviceId == "" then
 simulator:StopSimulationAsync()
 settle(0.75)
 local stopped = facts()
 for _, sizedByWindow in {"viewport", "topbar", "areas", "screens"} do stopped[sizedByWindow] = nil end
 return game:GetService("HttpService"):JSONEncode({device = simulator:GetDeviceAsync(), facts = stopped})
end
local read, result = pcall(function()
 local info = answer("GetDeviceInfoAsync", deviceId)
 if info then
  info = {name = info.Name, form = named(info.DeviceForm), custom = info.IsCustom == true, width = info.Width, height = info.Height, pixelDensity = info.PixelDensity, resolutionScale = info.ResolutionScale}
 end
 select(nil)
 local result = {device = deviceId, info = info, orientation = named(answer("GetOrientationAsync")), shapes = {}, requests = {}}
 local turns = pcall(function() simulator:SetOrientationAsync(Enum.ScreenOrientation.Portrait) end)
 for _, orientation in if turns then {"LandscapeLeft", "LandscapeRight", "Portrait"} else {"fixed"} do
  local turn = if turns then orientation else nil
  select(turn)
  local first = facts()
  result.shapes[orientation] = first
  local requests = {}
  local wanted = {{800, 600}, {1280, 720}}
  if first.resolution then table.insert(wanted, first.resolution) end
  if not isClient then wanted = if info then {{info.width, info.height}} else {{1920, 1080}} end
  for _, size in wanted do
   if pcall(function() simulator:SetResolutionAsync(size[1], size[2]) end) then
    settle(0.75)
    table.insert(requests, {size[1], size[2], table.unpack(viewport())})
   end
  end
  result.requests[orientation] = requests
 end
 return result
end)
if previous then
 if simulator:GetDeviceAsync() == "default" then simulator:SetDeviceAsync(deviceId) end
 simulator:SetScalingModeAsync(previous)
 simulator:StopSimulationAsync()
end
if not read then error(result, 0) end
return game:GetService("HttpService"):JSONEncode(result)
]==]
