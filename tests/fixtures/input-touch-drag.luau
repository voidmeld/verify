--!strict

return require "./input-touch-probe" {
	setup = [==[
local detector=Instance.new("UIDragDetector")
detector.ResponseStyle=Enum.UIDragDetectorResponseStyle.CustomOffset
detector.DragStyle=Enum.UIDragDetectorDragStyle.TranslatePlane
detector.Parent=button
]==],
	hooks = [==[
for _,name in {"DragStart","DragContinue","DragEnd"} do
 table.insert(connections,detector[name]:Connect(function(position)
  table.insert(rows,{name="detector."..name,position={position.X,position.Y},offset={detector.DragUDim2.X.Offset,detector.DragUDim2.Y.Offset}})
 end))
end
]==],
	finish = [==[
local lineScreen=Instance.new("ScreenGui"); lineScreen.Parent=game.Players.LocalPlayer.PlayerGui
local lineTarget=Instance.new("Frame"); lineTarget.Position=UDim2.fromOffset(50,30); lineTarget.Size=UDim2.fromOffset(250,200); lineTarget.Parent=lineScreen
local line=Instance.new("UIDragDetector"); line.ResponseStyle=Enum.UIDragDetectorResponseStyle.CustomOffset; line.DragStyle=Enum.UIDragDetectorDragStyle.TranslateLine; line.DragAxis=Vector2.new(2,0); line.Parent=lineTarget
task.wait(.1)
move(120,140); press(true,120,140); move(150,150); press(false,150,150)
assert(line.DragUDim2==UDim2.fromOffset(30,0), "touch line projects motion onto its axis")
assert(lineTarget.Position==UDim2.fromOffset(50,30), "custom line leaves its parent position untouched")
lineScreen:Destroy()
]==],
	expected = [==[[{"name":"down"},{"offset":[0,0],"name":"detector.DragStart","position":[120,93]},{"name":"button.MouseEnter"},{"state":"Enum.UserInputState.Begin","input":"Enum.UserInputType.Touch","name":"button.InputBegan","position":[120,93,0],"id":1,"key":"Enum.KeyCode.None","delta":[0,0,0]},{"state":"Enum.UserInputState.Begin","input":"Enum.UserInputType.Touch","name":"service.InputBegan","position":[120,93,0],"id":1,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"state":"Enum.UserInputState.Begin","input":"Enum.UserInputType.Touch","name":"service.TouchStarted","position":[120,93,0],"id":1,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"name":"move-inside"},{"offset":[30,10],"name":"detector.DragContinue","position":[150,103]},{"state":"Enum.UserInputState.Change","input":"Enum.UserInputType.Touch","name":"service.InputChanged","position":[150,103,0],"id":1,"key":"Enum.KeyCode.None","delta":[30,10,0],"processed":true},{"state":"Enum.UserInputState.Change","input":"Enum.UserInputType.Touch","name":"service.TouchMoved","position":[150,103,0],"id":1,"key":"Enum.KeyCode.None","delta":[30,10,0],"processed":true},{"name":"move-outside"},{"offset":[200,160],"name":"detector.DragContinue","position":[320,253]},{"name":"button.MouseLeave"},{"state":"Enum.UserInputState.Change","input":"Enum.UserInputType.Touch","name":"service.InputChanged","position":[320,253,0],"id":1,"key":"Enum.KeyCode.None","delta":[170,150,0],"processed":true},{"state":"Enum.UserInputState.Change","input":"Enum.UserInputType.Touch","name":"service.TouchMoved","position":[320,253,0],"id":1,"key":"Enum.KeyCode.None","delta":[170,150,0],"processed":true},{"name":"up-outside"},{"offset":[200,160],"name":"detector.DragEnd","position":[320,253]},{"state":"Enum.UserInputState.End","input":"Enum.UserInputType.Touch","name":"service.InputEnded","position":[320,253,0],"id":1,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"state":"Enum.UserInputState.End","input":"Enum.UserInputType.Touch","name":"service.TouchEnded","position":[320,253,0],"id":1,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"name":"tap"},{"offset":[0,0],"name":"detector.DragStart","position":[120,93]},{"name":"button.MouseEnter"},{"state":"Enum.UserInputState.Begin","input":"Enum.UserInputType.Touch","name":"button.InputBegan","position":[120,93,0],"id":2,"key":"Enum.KeyCode.None","delta":[0,0,0]},{"state":"Enum.UserInputState.Begin","input":"Enum.UserInputType.Touch","name":"service.InputBegan","position":[120,93,0],"id":2,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"state":"Enum.UserInputState.Begin","input":"Enum.UserInputType.Touch","name":"service.TouchStarted","position":[120,93,0],"id":2,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"offset":[0,0],"name":"detector.DragEnd","position":[120,93]},{"name":"button.MouseLeave"},{"state":"Enum.UserInputState.End","input":"Enum.UserInputType.Touch","name":"button.InputEnded","position":[120,93,0],"id":2,"key":"Enum.KeyCode.None","delta":[0,0,0]},{"state":"Enum.UserInputState.End","input":"Enum.UserInputType.Touch","name":"service.InputEnded","position":[120,93,0],"id":2,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true},{"state":"Enum.UserInputState.End","input":"Enum.UserInputType.Touch","name":"service.TouchEnded","position":[120,93,0],"id":2,"key":"Enum.KeyCode.None","delta":[0,0,0],"processed":true}]]==],
}
