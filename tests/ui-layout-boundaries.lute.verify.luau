--!strict

local Test = require "./harness"
local Client = require "./client-probe"

local probes = {
	require "./fixtures/ui-height-mutations",
	require "./fixtures/ui-text-scale-properties",
	require "./fixtures/ui-render-layout",
}

Test.it(
	"layout property changes match native conformance assertions",
	Client.matches("Layout", "ui-layout-boundaries", 600, probes)
)

local frames = [=[
local screen = Instance.new("ScreenGui", game.Players.LocalPlayer.PlayerGui)
local label = Instance.new("TextLabel",screen)
label.Size, label.AutomaticSize, label.Text = UDim2.fromOffset(150,0), Enum.AutomaticSize.Y, "one"
local follower = Instance.new("Frame",screen)
local render = game.RunService.RenderStepped
render:Wait()
local before, origin = follower.AbsoluteSize, follower.AbsolutePosition
label:GetPropertyChangedSignal("TextBounds"):Connect(function() follower.Size = UDim2.fromOffset(label.TextBounds.X,0) end)
label:GetPropertyChangedSignal("AbsoluteSize"):Connect(function() follower.Position = UDim2.fromOffset(0,label.AbsoluteSize.Y) end)
label.Text = "one\ntwo"
render:Wait()
assert(follower.Position.Y.Offset == label.AbsoluteSize.Y and follower.Size.X.Offset == label.TextBounds.X and follower.AbsoluteSize == before and follower.AbsolutePosition == origin)
render:Wait()
assert(follower.AbsoluteSize.X == label.TextBounds.X and follower.AbsolutePosition.Y == origin.Y + label.AbsoluteSize.Y)
local locked = false
task.defer(function()
 local ok, err = pcall(function() follower.Parent = game.Players.LocalPlayer.PlayerGui end)
 locked = not ok and string.find(tostring(err),"is locked") ~= nil
end)
screen:Destroy()
task.wait()
return locked
]=]
Test.it(
	"listener writes move geometry next frame",
	Client.matches("Layout", "frames", 30, { frames }, { manualFrames = true })
)
return nil
