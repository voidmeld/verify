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
 if case.canvas then
  frame = Instance.new("ScrollingFrame")
  frame.CanvasSize = UDim2.fromOffset(case.canvas[1], case.canvas[2])
 end
 frame.Size, frame.Parent = if case.within then UDim2.fromOffset(case.within[1], case.within[2]) else UDim2.fromOffset(1200, 600), screen
 if case.outset then
  local padding, edge = Instance.new("UIPadding"), UDim.new(0, case.outset)
  padding.PaddingLeft, padding.PaddingRight, padding.PaddingTop, padding.PaddingBottom = edge, edge, edge, edge
  padding.Parent = frame
 end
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
 if case.offset then label.Position = UDim2.fromOffset(case.offset[1], case.offset[2]) end
 if case.anchor then label.AnchorPoint = Vector2.new(case.anchor[1], case.anchor[2]) end
 if case.largest or case.smallest then
  local limit = Instance.new("UITextSizeConstraint")
  limit.MaxTextSize, limit.MinTextSize, limit.Parent = case.largest or 100, case.smallest or 1, label
 end
 if case.flex then
  local item = Instance.new("UIFlexItem")
  item.FlexMode, item.Parent = Enum.UIFlexMode[case.flex], label
 end
 label.Parent = frame
 return frame, label
end
local probes, seen = {}, {}
for _, case in cases do
 if case.family ~= "DoesNotExist" then
  local own = faceOf(case)
  local fallback = Font.new("rbxasset://fonts/families/SourceSansPro.json", if own.Weight == Enum.FontWeight.Medium then Enum.FontWeight.Regular else own.Weight)
  for _, font in {fallback, own} do
   local name = font.Family .. "/" .. font.Weight.Name
   local probe = probes[name] or {font = font, text = ""}
   if not probes[name] then
    probes[name], seen[name] = probe, {}
    table.insert(probes, probe)
   end
   for character in string.gmatch(case.text, utf8.charpattern) do
    if not seen[name][character] then
     seen[name][character] = true
     probe.text ..= character
    end
   end
  end
 end
end
return steady(probes, function()
local readings = {}
for start = 1, #cases, BATCH do
 local frames, labels = {}, {}
 for index = start, math.min(start + BATCH - 1, #cases) do
  if not cases[index].service and not cases[index].bounds then frames[index], labels[index] = build(cases[index]) end
 end
 task.wait(settleSeconds)
 for index = start, math.min(start + BATCH - 1, #cases) do
  local case, label = cases[index], labels[index]
  if label then
   readings[index] = {label.TextBounds.X, label.TextBounds.Y, if label.TextFits then 1 else 0, label.AbsoluteSize.X, label.AbsoluteSize.Y}
   frames[index]:Destroy()
  elseif case.bounds then
   local parameters = Instance.new("GetTextBoundsParams")
   parameters.Text, parameters.Font = string.rep(case.text, case.copies or 1), faceOf(case)
   parameters.Size, parameters.Width = case.size, case.width
   local bounds = game:GetService("TextService"):GetTextBoundsAsync(parameters)
   readings[index] = {bounds.X, bounds.Y, 1, 0, 0}
  else
   local bounds = game.TextService:GetTextSize(case.text, case.size, Enum.Font[if case.family == "LegacyArial" then "Legacy" else case.family == "SourceSansPro" and "SourceSans" or case.family], Vector2.new(case.width, case.height))
   readings[index] = {bounds.X, bounds.Y, 1, 0, 0}
  end
 end
end
return game:GetService("HttpService"):JSONEncode(readings)
end)
]==]
