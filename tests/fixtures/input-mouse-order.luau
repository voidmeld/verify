--!strict

return [==[
local input,run=game:GetService("UserInputService"),game:GetService("RunService")
local device=assert(input:CreateVirtualInput())
local screen=Instance.new("ScreenGui")
screen.IgnoreGuiInset,screen.Parent=true,assert(game.Players.LocalPlayer).PlayerGui
local rows,connections={},{}
local function watch(signal,handler) table.insert(connections,signal:Connect(handler)) end
local function stale(x,y)
 local at=input:GetMouseLocation()
 return if at.X==x and at.Y==y then "" else " stale"
end
local function make(class,name,x,width,parent,active)
 local object=Instance.new(class)
 object.Name,object.Active=name,active
 object.Position,object.Size=UDim2.fromOffset(x,0),UDim2.fromOffset(width,100)
 object.Parent=parent
 for _,event in {"MouseMoved","MouseEnter","MouseLeave"} do
  watch(object[event],function(x,y) table.insert(rows,name.." "..event..stale(x,y)) end)
 end
 for _,event in {"InputBegan","InputChanged","InputEnded"} do
  watch(object[event],function() table.insert(rows,name.." "..event) end)
 end
 return object
end
local outer=make("Frame","outer",100,400,screen,false)
outer.Position=UDim2.fromOffset(100,100)
local left=make("TextButton","left",0,100,outer,true)
make("Frame","top",0,50,left,true)
make("Frame","right",100,100,outer,true)
local function settle(expected,label)
 for _=1,3 do run.Heartbeat:Wait() end
 local seen=table.concat(rows,", ")
 table.clear(rows)
 assert(seen==expected,label..": expected "..expected.."; saw "..seen)
end
device:SendMousePosition(Vector2.new(60,450))
for _=1,3 do run.Heartbeat:Wait() end
table.clear(rows)
device:SendMousePosition(Vector2.new(110,110))
settle("top MouseMoved, left MouseMoved, outer MouseMoved, top MouseEnter, top InputBegan, left MouseEnter, left InputBegan, outer MouseEnter, outer InputBegan","enter")
device:SendMousePosition(Vector2.new(120,110))
settle("top MouseMoved, left MouseMoved, outer MouseMoved, top InputChanged, left InputChanged, outer InputChanged","move inside")
device:SendMousePosition(Vector2.new(210,110))
settle("right MouseMoved, outer MouseMoved, outer InputChanged, top MouseLeave, top InputEnded, left MouseLeave, left InputEnded, right MouseEnter, right InputBegan","move to a sibling")
device:SendMousePosition(Vector2.new(60,450))
settle("right MouseLeave, right InputEnded, outer MouseLeave, outer InputEnded","leave")
for _,connection in connections do connection:Disconnect() end
table.clear(connections)
local function place(object) return object.UserInputType.Name.." "..(object.Position.X+game.GuiService:GetGuiInset().X)..stale(object.Position.X+game.GuiService:GetGuiInset().X,object.Position.Y+game.GuiService:GetGuiInset().Y) end
watch(input.InputBegan,function(object) table.insert(rows,"began "..place(object)) task.defer(table.insert,rows,"deferred") end)
watch(input.InputChanged,function(object) table.insert(rows,"changed "..place(object)) end)
watch(input.InputEnded,function(object) table.insert(rows,"ended "..place(object)) end)
watch(run.RenderStepped,function() if #rows>0 and rows[#rows]~="frame" then table.insert(rows,"frame") end end)
local target=Vector2.new(520,300)
run.Heartbeat:Wait()
device:SendMouseButton(target,Enum.UserInputType.MouseButton1,true,0)
settle("began MouseButton1 520, deferred, frame","press without a move")
device:SendMouseButton(target,Enum.UserInputType.MouseButton1,false,0)
settle("ended MouseButton1 520, frame","release without a move")
device:SendMousePosition(Vector2.new(60,450))
for _=1,3 do run.Heartbeat:Wait() end
table.clear(rows)
device:SendMousePosition(target)
device:SendMouseButton(target,Enum.UserInputType.MouseButton1,true,0)
settle("began MouseButton1 520, deferred, changed MouseMovement 520, frame","move and press")
device:SendMouseButton(target,Enum.UserInputType.MouseButton1,false,0)
settle("ended MouseButton1 520, frame","last release")
for _,connection in connections do connection:Disconnect() end
screen:Destroy()
return true
]==]
