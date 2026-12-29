--!strict

return function(wraps: boolean, data: string): string
	return `local wraps = {wraps}\n`
		.. [==[
local screen=Instance.new("ScreenGui")
screen.IgnoreGuiInset,screen.Parent=true,game.Players.LocalPlayer.PlayerGui
local function near(actual,expected,label) assert(math.abs(actual-expected)<0.001,label .. ': ' .. actual .. ' expected ' .. expected) end
local observations=game.HttpService:JSONDecode([=[]==]
		.. data
		.. [==[]=])
local observationIndex=0
for _,direction in {"Horizontal","Vertical"} do
 for _,main in {"None","Fill"} do
  for _,cross in {"None","Fill"} do
   for _,kind in {"FitWithinMaxSize","ScaleWithParentSize"} do
    for _,axis in {"Width","Height"} do
     for _,ratio in {0.5,1,2} do
      for _,limited in {false,true} do
       local horizontal=direction=="Horizontal"
       local parent=Instance.new("Frame")
       parent.Size,parent.Parent=UDim2.fromOffset(if horizontal then 240 else 160,if horizontal then 160 else 240),screen
       local list=Instance.new("UIListLayout")
       list.FillDirection,list.Padding,list.SortOrder=Enum.FillDirection[direction],UDim.new(0,8),Enum.SortOrder.LayoutOrder
       list.HorizontalFlex=Enum.UIFlexAlignment[if horizontal then main else cross]
       list.VerticalFlex=Enum.UIFlexAlignment[if horizontal then cross else main]
       if wraps then list.Wraps=true end
       list.Parent=parent
       local cells={}
       for index,shape in {{100,40},{50,30}} do
        local node=Instance.new("Frame")
        node.Size=UDim2.fromOffset(if horizontal then shape[1] else shape[2],if horizontal then shape[2] else shape[1])
        node.LayoutOrder,node.Parent=index,parent
        local aspect=Instance.new("UIAspectRatioConstraint")
        aspect.AspectRatio,aspect.AspectType,aspect.DominantAxis,aspect.Parent=ratio,Enum.AspectType[kind],Enum.DominantAxis[axis],node
        if limited then
         local limit=Instance.new("UISizeConstraint")
         limit.MinSize,limit.MaxSize,limit.Parent=Vector2.new(20,10),Vector2.new(90,70),node
        end
        cells[index]=node
       end
       task.wait(0.02)
       local bounds={}
       for _,cell in cells do local at=cell.AbsolutePosition-parent.AbsolutePosition;table.insert(bounds,{at.X,at.Y,cell.AbsoluteSize.X,cell.AbsoluteSize.Y}) end
       observationIndex += 1
local expected=observations[observationIndex]
for cellIndex,actual in bounds do for axis=1,4 do near(actual[axis],expected.cells[cellIndex][axis],"aspect flex " .. observationIndex .. "/" .. cellIndex .. "/" .. axis) end end
near(list.AbsoluteContentSize.X,expected.content[1],"aspect content width " .. observationIndex)
near(list.AbsoluteContentSize.Y,expected.content[2],"aspect content height " .. observationIndex)
       parent:Destroy()
      end
     end
    end
   end
  end
 end
end

screen:Destroy()
return true
]==]
end
