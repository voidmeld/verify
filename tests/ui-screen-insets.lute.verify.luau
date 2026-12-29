--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local UF = require "./lib/ui-fixture"
local it, expect = Test.it, Test.expect

local probe = [==[
local simulator = game:GetService("StudioDeviceSimulatorService")
local playerGui = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local expected = {
	iphone_14 = { None = { -47, -58, 844, 390 }, CoreUISafeInsets = { 0, 0, 750, 332 }, DeviceSafeInsets = { 0, -58, 750, 390 }, TopbarSafeInsets = { 164, -58, 586, 58 } },
	hd_1080 = { None = { 0, -58, 1920, 1080 }, CoreUISafeInsets = { 0, 0, 1920, 1022 }, DeviceSafeInsets = { 0, -58, 1920, 1080 }, TopbarSafeInsets = { 164, -58, 1756, 58 } },
}
for _, id in { "iphone_14", "hd_1080" } do
	simulator:SetDeviceAsync(id)
	if id == "iphone_14" then
		simulator:SetOrientationAsync(Enum.ScreenOrientation.LandscapeLeft)
	end
	for _ = 1, 10 do task.wait() end
	for mode, area in expected[id] do
		local screen = Instance.new("ScreenGui")
		screen.ScreenInsets = Enum.ScreenInsets[mode]
		local frame = Instance.new("Frame")
		frame.Size = UDim2.fromScale(1, 1)
		frame.Parent = screen
		screen.Parent = playerGui
		task.wait()
		task.wait()
		assert(frame.AbsolutePosition == Vector2.new(area[1], area[2]), id .. " " .. mode .. " position " .. tostring(frame.AbsolutePosition))
		assert(frame.AbsoluteSize == Vector2.new(area[3], area[4]), id .. " " .. mode .. " size " .. tostring(frame.AbsoluteSize))
		screen:Destroy()
	end
end
local screen = Instance.new("ScreenGui")
assert(screen.ScreenInsets == Enum.ScreenInsets.CoreUISafeInsets, "default insets")
screen.IgnoreGuiInset = true
assert(screen.ScreenInsets == Enum.ScreenInsets.DeviceSafeInsets, "ignoring the inset selects device safe insets")
screen.IgnoreGuiInset = false
assert(screen.ScreenInsets == Enum.ScreenInsets.CoreUISafeInsets, "restoring the inset selects core UI safe insets")
screen:Destroy()
return true
]==]

it("screen insets place each ScreenGui in its captured device area", function(own)
	local bridge, engine, created = UF.screenAreaBridge(own, "Insets")
	local complete = Client.run(own, bridge, created, "ui-screen-insets", 600, { probe })
	expect(created.device().guiInset):toEqual { 0, 58, 0, 0 }
	expect(bridge.environment.scheduler.failures):toEqual {}
	expect(engine.diagnostics):toEqual {}
	expect(complete):toBe(true)
end)

return nil
