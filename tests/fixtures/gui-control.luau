--!strict

local Probe = require "../lib/conformance-probe"

return Probe.body [==[
local Control,guiTarget=...
local playerGui=game.Players.LocalPlayer.PlayerGui
local screen=mk("ScreenGui",{ZIndexBehavior=Enum.ZIndexBehavior.Sibling,DisplayOrder=1000},playerGui)
local list=mk("ScrollingFrame",{Position=uo(100,50),Size=uo(200,300),CanvasSize=uo(0,1200),ScrollBarThickness=0},screen)
local button=mk("TextButton",{Position=uo(20,800),Size=uo(120,40)},list)
mk("TextLabel",{Size=us(1,1),BackgroundTransparency=0},button)
local shade=mk("Frame",{Size=us(1,1),ZIndex=10,Active=true,Visible=false,BackgroundTransparency=1},screen)
local clicks=0; button.Activated:Connect(function() clicks+=1 end)
local virtual=game:GetService("UserInputService"):CreateVirtualInput()
local clock={now=time,sleep=function(s) task.wait(s) end}
local pointer=Control.mouse({
 mouse=function(_,x,y,d) virtual:SendMousePosition(v2(x,y)); virtual:SendMouseButton(v2(x,y),Enum.UserInputType.MouseButton1,d) end,
 wheel=function(x,y,delta) virtual:SendMousePosition(v2(x,y)); virtual:SendPointerAction(v2(x,y),{Wheel=delta}) end,
},clock)
local target=guiTarget.of(function() return button end,{playerGui=playerGui,guiService=game:GetService("GuiService")})
local function press(s) local b=clicks; return Control.press{target=target,pointer=pointer,timing={clock=clock,confirm=function() return clicks>b end,timeoutSeconds=s,confirmSeconds=0.5}} end
local function expect(o,r) assert(o.reason==r,`wanted {r}, got {o.reason} after {o.scrolls} scrolls`) end
task.wait(0.2); assert(target.see().shown==nil,"the button starts below the list")
shade.Visible=true; list.CanvasPosition=v2(0,700); task.wait(0.2); expect(press(1),"covered")
shade.Visible=false; list.CanvasPosition=Vector2.zero; task.wait(0.2)
local pressed=press(15); expect(pressed,"confirmed"); assert(pressed.scrolls>0 and clicks==1,"the button needs a scroll and one click")
button.Active=false; expect(press(1),"disabled"); button.Active=true; screen.Enabled=false; expect(press(1),"hidden")
assert(clicks==1,"a refused press reached the button"); screen:Destroy()
]==]
