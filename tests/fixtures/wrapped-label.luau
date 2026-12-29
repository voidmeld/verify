--!strict

return function(family: string): string
	return [==[
local function near(a, b, e) return math.abs(a - b) <= (e or 0.001) end
local params = Instance.new("GetTextBoundsParams")
params.Font, params.Size = Font.new("rbxasset://fonts/families/]==] .. family .. [==[.json"), 14
params.Text = "A"
game.TextService:GetTextBoundsAsync(params)
local screen = Instance.new("ScreenGui")
screen.IgnoreGuiInset, screen.Parent = true, game.Players.LocalPlayer.PlayerGui
local texts = {"", "Hello world", string.rep("Wrapped text ", 6), "Hello\nworld"}
for _, scale in {0.5, 1, 2} do
 local seen = {}
 for _, lineHeight in {1, 1.2, 2} do
  for index, text in texts do
   local tag = scale .. "/" .. lineHeight .. "/" .. index
   local frame = Instance.new("Frame")
   frame.Size, frame.Parent = UDim2.fromOffset(200, 500), screen
   local scaler = Instance.new("UIScale")
   scaler.Scale, scaler.Parent = scale, frame
   local label = Instance.new("TextLabel")
   label.FontFace, label.TextSize, label.LineHeight = params.Font, 14, lineHeight
   label.Text, label.TextWrapped = text, true
   label.Size, label.AutomaticSize = UDim2.fromOffset(100, 0), Enum.AutomaticSize.Y
   label.Parent = frame
   task.wait(0.05)
   params.Text, params.Width = text, 100
   local api = game.TextService:GetTextBoundsAsync(params)
   local bounds, size = label.TextBounds, label.AbsoluteSize
   assert(near(size.X, 100 * scale), "automatic height keeps the width " .. tag)
   assert(near(size.Y, bounds.Y), "automatic height follows the text bounds " .. tag .. ": " .. tostring(size) .. " " .. tostring(bounds))
   assert(bounds.X <= 100 * scale + 0.001, "wrapped width stays within the constraint " .. tag)
   assert((text == "") == (bounds.X == 0) and (text == "") == (api.X == 0), "only empty text has zero width " .. tag)
]==]
end
