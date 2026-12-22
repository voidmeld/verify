--!strict

return [==[
local simulator=game:GetService("StudioDeviceSimulatorService")
simulator:SetDeviceAsync("iphone_14")
simulator:SetOrientationAsync(Enum.ScreenOrientation.Portrait)
task.wait(1)
local device=game:GetService("UserInputService"):CreateVirtualInput()
local screen=Instance.new("ScreenGui")
screen.IgnoreGuiInset,screen.Parent=true,game.Players.LocalPlayer.PlayerGui
local rows,connections={},{}
local button=Instance.new("TextButton")
button.Text,button.Position,button.Size,button.Parent="",UDim2.fromOffset(50,150),UDim2.fromOffset(200,200),screen
for _,event in {"MouseMoved","MouseEnter","MouseLeave","InputBegan","InputChanged","InputEnded","MouseButton1Down"} do
 table.insert(connections,button[event]:Connect(function() table.insert(rows,event) end))
end
local function settle(expected,label)
 task.wait(.1)
 local seen=table.concat(rows,", ")
 table.clear(rows)
 assert(seen==expected,label..": expected "..expected.."; saw "..seen)
end
task.wait(.1)
device:SendMouseButton(Vector2.new(100,200),Enum.UserInputType.MouseButton1,true)
settle("MouseButton1Down, MouseEnter, InputBegan","touch")
device:SendMousePosition(Vector2.new(120,220))
settle("MouseMoved, InputChanged","move inside")
device:SendMousePosition(Vector2.new(320,500))
settle("MouseLeave, InputEnded","move outside")
device:SendMousePosition(Vector2.new(120,220))
settle("MouseMoved, MouseEnter, InputBegan","move back")
device:SendMouseButton(Vector2.new(120,220),Enum.UserInputType.MouseButton1,false)
task.wait(.1)
for _,connection in connections do connection:Disconnect() end
table.clear(connections)
button:Destroy()
local function make(class,name,width,parent,active)
 local object=Instance.new(class)
 object.Name,object.Active,object.Size=name,active,UDim2.fromOffset(width,200)
 object.Parent=parent
 local events={"MouseMoved","MouseEnter","MouseLeave","InputBegan","InputChanged","InputEnded","TouchLongPress"}
 if object:IsA("GuiButton") then
  object.Text=""
  for _,event in {"MouseButton1Down","MouseButton1Up","MouseButton1Click","Activated"} do table.insert(events,event) end
 end
 for _,event in events do
  table.insert(connections,object[event]:Connect(function() table.insert(rows,name.." "..event) end))
 end
 return object
end
local panel=make("Frame","panel",250,screen,false)
panel.Position=UDim2.fromOffset(50,150)
local outer=make("TextButton","outer",200,panel,true)
local inner=make("TextButton","inner",100,outer,true)
inner.ZIndex=2
local processed
table.insert(connections,game.UserInputService.InputBegan:Connect(function(_,value) processed=value end))
local function press(x,down,expected,label)
 device:SendMouseButton(Vector2.new(x,200),Enum.UserInputType.MouseButton1,down)
 settle(expected,label)
end
task.wait(.1)
table.clear(rows)
press(100,true,"inner MouseButton1Down, inner MouseEnter, inner InputBegan, outer MouseEnter, panel MouseEnter","touch a nested button")
device:SendMousePosition(Vector2.new(200,200))
settle("outer MouseMoved, panel MouseMoved, outer InputChanged, inner MouseLeave, inner InputEnded","move to the outer button")
device:SendMousePosition(Vector2.new(100,200))
settle("inner MouseMoved, outer MouseMoved, panel MouseMoved, inner MouseEnter, inner InputBegan","move back to the nested button")
press(100,false,"inner MouseButton1Up, inner Activated, inner MouseButton1Click, inner MouseLeave, inner InputEnded, outer MouseLeave, panel MouseLeave","release the nested button")
inner.Active=false
press(100,true,"inner MouseButton1Down, inner MouseEnter, inner InputBegan, outer MouseEnter, outer InputBegan, panel MouseEnter","touch a nested button that is not active")
assert(processed==true,"an active button processes the touch")
press(100,false,"inner MouseButton1Up, inner MouseButton1Click, outer Activated, outer MouseButton1Click, inner MouseLeave, inner InputEnded, outer MouseLeave, outer InputEnded, panel MouseLeave","release a nested button that is not active")
outer.Active=false
press(100,true,"inner MouseButton1Down, inner MouseEnter, inner InputBegan, outer MouseEnter, outer InputBegan, panel MouseEnter, panel InputBegan","touch buttons that are not active")
assert(processed==false,"buttons that are not active leave the touch unprocessed")
press(100,false,"inner MouseButton1Up, inner MouseButton1Click, outer MouseButton1Click, inner MouseLeave, inner InputEnded, outer MouseLeave, outer InputEnded, panel MouseLeave, panel InputEnded","release buttons that are not active")
inner:Destroy()
outer.Active=true
local cover=make("Frame","cover",100,panel,true)
cover.ZIndex=2
task.wait(.1)
table.clear(rows)
press(100,true,"outer MouseButton1Down, cover MouseEnter, cover InputBegan, outer MouseEnter, panel MouseEnter","touch an active cover")
task.wait(.6)
settle("cover TouchLongPress","hold an active cover")
press(100,false,"outer MouseButton1Up, cover MouseLeave, cover InputEnded, outer MouseLeave, panel MouseLeave, cover TouchLongPress","release an active cover")
press(200,true,"outer MouseButton1Down, outer MouseEnter, outer InputBegan, panel MouseEnter","touch beside the cover")
device:SendMousePosition(Vector2.new(100,200))
settle("cover MouseMoved, outer MouseMoved, panel MouseMoved, cover MouseEnter, cover InputBegan","move below the cover")
press(100,false,"outer MouseButton1Up, cover MouseLeave, cover InputEnded, outer MouseLeave, panel MouseLeave","release below the cover")
for _,connection in connections do connection:Disconnect() end
screen:Destroy()
simulator:StopSimulationAsync()
return true
]==]
