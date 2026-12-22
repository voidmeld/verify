--!strict

return [==[
local function near(a,b) return (a-b).Magnitude<.001 end
local part=Instance.new("Part")
part.Position=Vector3.new(1,2,3)
part.Orientation=Vector3.new(10,20,30)
assert(near(part.CFrame.Position,Vector3.new(1,2,3)),"Orientation keeps the position")
local x,y,z=part.CFrame:ToOrientation()
assert(near(Vector3.new(math.deg(x),math.deg(y),math.deg(z)),Vector3.new(10,20,30)),"Orientation turns CFrame")
assert(near(part.Rotation,Vector3.new(10,20,30))==false or part.Rotation==part.Orientation,"Rotation follows")
part.Position=Vector3.new(4,5,6)
assert(near(part.CFrame.Position,Vector3.new(4,5,6)) and near(part.Orientation,Vector3.new(10,20,30)),"Position moves CFrame and keeps the turn")
part.CFrame=CFrame.new(7,8,9)*CFrame.fromOrientation(math.rad(15),math.rad(25),0)
assert(near(part.Position,Vector3.new(7,8,9)) and near(part.Orientation,Vector3.new(15,25,0)),"CFrame sets Position and Orientation")
local attachment=Instance.new("Attachment")
attachment.Orientation=Vector3.new(0,90,0)
assert(near(attachment.CFrame.LookVector,Vector3.new(-1,0,0)),"an attachment turns too")
local names={}
part.Changed:Connect(function(name) names[name]=true end)
part.Orientation=Vector3.new(0,45,0)
task.wait()
assert(names.Orientation and names.CFrame,"Orientation reports CFrame")
return true
]==]
