--!strict

return [==[
local screen = Instance.new("ScreenGui", game.Players.LocalPlayer.PlayerGui)
local function automatic(class, parent, size, maxWidth, maxHeight)
 local item = Instance.new(class, parent)
 item.AutomaticSize, item.Size = Enum.AutomaticSize.Y, size
 if maxWidth then Instance.new("UISizeConstraint", item).MaxSize = Vector2.new(maxWidth, maxHeight) end
 return item
end
local function text(class, parent, size, maxWidth)
 local item = automatic(class, parent, size, maxWidth, math.huge)
 item.FontFace = Font.new("rbxasset://fonts/families/BuilderSans.json")
 item.TextWrapped, item.TextSize = true, 16
 return item
end
local fill = UDim2.new(1, 0, 0, 0)
local scroll = automatic("ScrollingFrame", screen, fill, 360, 240)
scroll.CanvasSize, scroll.AutomaticCanvasSize = UDim2.new(), Enum.AutomaticSize.Y
scroll.ScrollingDirection = Enum.ScrollingDirection.Y
local list = Instance.new("UIListLayout", scroll)
list.HorizontalFlex = Enum.UIFlexAlignment.Fill
local rows = {}
for i = 1, 50 do
 rows[i] = text("TextLabel", scroll, fill)
 rows[i].Text = "Record " .. i
 if i == 3 or i == 50 then
  task.wait(.05)
  assert(scroll.AbsoluteSize == Vector2.new(360, i*16), tostring(scroll.AbsoluteSize))
 end
end
scroll.UISizeConstraint.MaxSize = Vector2.new(math.huge,240)
task.wait(.05)
assert(scroll.AbsoluteSize.Y == 800 and scroll.AbsoluteCanvasSize.Y == 800, tostring(scroll.AbsoluteSize))
for _, row in rows do row.TextSize = 28 end
task.wait(.05)
assert(list.AbsoluteContentSize.Y == 1400 and scroll.AbsoluteSize.Y == 1400, tostring(scroll.AbsoluteSize))
assert(scroll.AbsoluteWindowSize.Y == 1400 and scroll.AbsoluteCanvasSize.Y == 1400)
local function padded(item, x, y)
 local pad = Instance.new("UIPadding", item)
 pad.PaddingLeft, pad.PaddingRight = UDim.new(0,x), UDim.new(0,x)
 pad.PaddingTop, pad.PaddingBottom = UDim.new(0,y), UDim.new(0,y)
end
local failures = {}
local function check(item, width, x, y)
 task.wait(.05)
 local size, bounds = item.AbsoluteSize, item.TextBounds
 local report = string.format("%s %d size=%s bounds=%s fits=%s wrapped=%s padding=%d,%d",
  item.ClassName,item.TextSize,tostring(size),tostring(bounds),tostring(item.TextFits),tostring(item.TextWrapped),x,y)
 local fits = size.X == width and bounds.X <= width-2*x and bounds.Y > item.TextSize and size.Y == bounds.Y+2*y
 if not fits or not item.TextFits then table.insert(failures,report) end
end
local room = Instance.new("Frame", screen)
room.Size = UDim2.fromOffset(450,120)
local title = text("TextLabel", room, UDim2.new(1,-56,0,0), math.huge)
padded(title,8,6)
title.Text = "Crew commands"
task.wait(.05)
assert(title.AbsoluteSize == Vector2.new(394,28) and title.TextFits)
title.Text = "Crew commands for the next rescue approach: inspect the route, confirm the crossing and wait for the rest of the team before moving to the next checkpoint"
check(title,394,8,6)
local panel = automatic("Frame",screen,fill,400,math.huge)
panel.UISizeConstraint.MinSize = Vector2.new(220,0)
Instance.new("UIListLayout",panel)
local button = text("TextButton",panel,UDim2.new(1,0,0,44))
padded(button,24,8)
button.Text = "Your selected driver is ready. Please confirm the selected driver and race details before continuing."
for _, width in {400,220} do
 panel.Size = UDim2.fromOffset(if width == 400 then 960 else 180,0)
 for _, size in {16,20,24,28} do
  button.TextSize = size
  check(button,width,24,8)
 end
end
screen:Destroy()
assert(#failures == 0, table.concat(failures,"\n"))
return true
]==]
