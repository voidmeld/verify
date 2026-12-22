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
screen:Destroy()
simulator:StopSimulationAsync()
return true
]==]
