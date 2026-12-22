--!strict
return [==[
local Control, guiTarget = ...
local playerGui = game.Players.LocalPlayer.PlayerGui
local screen = Instance.new("ScreenGui")
screen.ZIndexBehavior, screen.DisplayOrder = Enum.ZIndexBehavior.Sibling, 1000
screen.Parent = playerGui
local list = Instance.new("ScrollingFrame")
list.Position, list.Size = UDim2.fromOffset(100, 50), UDim2.fromOffset(200, 300)
list.CanvasSize, list.ScrollBarThickness = UDim2.fromOffset(0, 1200), 0
list.Parent = screen
local button = Instance.new("TextButton")
button.Position, button.Size = UDim2.fromOffset(20, 800), UDim2.fromOffset(120, 40)
button.Parent = list
local label = Instance.new("TextLabel")
label.Size, label.BackgroundTransparency, label.Parent = UDim2.fromScale(1, 1), 0, button
local shade = Instance.new("Frame")
shade.Size, shade.ZIndex, shade.Active, shade.Visible = UDim2.fromScale(1, 1), 10, true, false
shade.BackgroundTransparency, shade.Parent = 1, screen
local clicks = 0
button.Activated:Connect(function() clicks += 1 end)
local virtual = game:GetService("UserInputService"):CreateVirtualInput()
local clock = { now = time, sleep = function(seconds) task.wait(seconds) end }
local pointer = Control.mouse({
	mouse = function(_, x, y, down)
		virtual:SendMousePosition(Vector2.new(x, y))
		virtual:SendMouseButton(Vector2.new(x, y), Enum.UserInputType.MouseButton1, down)
	end,
	wheel = function(x, y, delta)
		virtual:SendMousePosition(Vector2.new(x, y))
		virtual:SendPointerAction(Vector2.new(x, y), { Wheel = delta })
	end,
}, clock)
local target = guiTarget.of(function() return button end, {
	playerGui = playerGui,
	guiService = game:GetService("GuiService"),
})
local function press(seconds)
	local before = clicks
	return Control.press {
		target = target,
		pointer = pointer,
		timing = {
			clock = clock,
			confirm = function() return clicks > before end,
			timeoutSeconds = seconds,
			confirmSeconds = 0.5,
		},
	}
end
local function expect(outcome, reason)
	assert(outcome.reason == reason, `wanted {reason}, got {outcome.reason} after {outcome.scrolls} scrolls`)
end
task.wait(0.2)
assert(target.see().shown == nil, "the button starts below the list")
shade.Visible = true
list.CanvasPosition = Vector2.new(0, 700)
task.wait(0.2)
expect(press(1), "covered")
shade.Visible = false
list.CanvasPosition = Vector2.zero
task.wait(0.2)
local pressed = press(15)
expect(pressed, "confirmed")
assert(pressed.scrolls > 0 and clicks == 1, "the button needs a scroll and one click")
button.Active = false
expect(press(1), "disabled")
button.Active = true
screen.Enabled = false
expect(press(1), "hidden")
assert(clicks == 1, "a refused press reached the button")
screen:Destroy()
return true
]==]
