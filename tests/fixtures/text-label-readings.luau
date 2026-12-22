--!strict

return [==[
local cases = game:GetService("HttpService"):JSONDecode(casesJson)
local screen = Instance.new("ScreenGui")
screen.Parent = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local BATCH = 40
local function faceOf(case)
 return Font.new("rbxasset://fonts/families/" .. case.family .. ".json", Enum.FontWeight[case.weight or "Regular"])
end
local function build(case)
 local frame = Instance.new("Frame")
 frame.Size, frame.Parent = UDim2.fromOffset(1200, 600), screen
 if case.factor then
  local scale = Instance.new("UIScale")
  scale.Scale, scale.Parent = case.factor, frame
 end
 if case.flex then
  frame.Size = UDim2.fromOffset(300, 0)
  frame.AutomaticSize = Enum.AutomaticSize.Y
  local list = Instance.new("UIListLayout")
  list.FillDirection, list.SortOrder, list.Parent = Enum.FillDirection.Horizontal, Enum.SortOrder.LayoutOrder, frame
  local block = Instance.new("Frame")
  block.Size, block.LayoutOrder, block.Parent = UDim2.fromOffset(40, 40), 1, frame
 end
 local label = Instance.new("TextLabel")
 label.FontFace, label.TextSize = faceOf(case), case.size
 label.RichText = case.rich == true
 label.Text, label.LayoutOrder = case.text, 2
 label.TextScaled = case.scaled == true
 label.TextWrapped = case.wrapped == true
 label.LineHeight = case.spacing or 1
 label.TextTruncate = Enum.TextTruncate[case.truncate or "None"]
 label.AutomaticSize = Enum.AutomaticSize[case.automatic or "None"]
 label.Size = UDim2.fromOffset(case.width, case.height)
 if case.largest then
  local limit = Instance.new("UITextSizeConstraint")
  limit.MaxTextSize, limit.Parent = case.largest, label
 end
 if case.flex then
  local item = Instance.new("UIFlexItem")
  item.FlexMode, item.Parent = Enum.UIFlexMode[case.flex], label
 end
 label.Parent = frame
 return frame, label
end
for _, case in cases do
 if not case.service then
  local params = Instance.new("GetTextBoundsParams")
  params.Text, params.Font, params.Size, params.Width = "A", faceOf(case), 14, 0
  if case.family ~= "DoesNotExist" then game.TextService:GetTextBoundsAsync(params) end
  params:Destroy()
 end
end
local readings = {}
for start = 1, #cases, BATCH do
 local frames, labels = {}, {}
 for index = start, math.min(start + BATCH - 1, #cases) do
  if not cases[index].service then frames[index], labels[index] = build(cases[index]) end
 end
 task.wait(settleSeconds)
 for index = start, math.min(start + BATCH - 1, #cases) do
  local case, label = cases[index], labels[index]
  if label then
   readings[index] = {label.TextBounds.X, label.TextBounds.Y, if label.TextFits then 1 else 0, label.AbsoluteSize.X, label.AbsoluteSize.Y}
   frames[index]:Destroy()
  else
   local bounds = game.TextService:GetTextSize(case.text, case.size, Enum.Font[if case.family == "LegacyArial" then "Legacy" else case.family == "SourceSansPro" and "SourceSans" or case.family], Vector2.new(case.width, case.height))
   readings[index] = {bounds.X, bounds.Y, 1, 0, 0}
  end
 end
end
screen:Destroy()
return game:GetService("HttpService"):JSONEncode(readings)
]==]
