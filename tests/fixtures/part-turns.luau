--!strict

return [==[
local function near(a,b) return (a-b).Magnitude<.001 end
local part=Instance.new("Part")
part.Position=Vector3.new(1,2,3)
part.Orientation=Vector3.new(10,20,30)
assert(near(part.CFrame.Position,Vector3.new(1,2,3)),"Orientation keeps the position")
local x,y,z=part.CFrame:ToOrientation()
assert(near(Vector3.new(math.deg(x),math.deg(y),math.deg(z)),Vector3.new(10,20,30)),"Orientation turns CFrame")
x,y,z=part.CFrame:ToEulerAnglesXYZ()
assert(near(part.Rotation,Vector3.new(math.deg(x),math.deg(y),math.deg(z))),"Rotation gives the same turn in its own axis order")
part.Position=Vector3.new(4,5,6)
assert(near(part.CFrame.Position,Vector3.new(4,5,6)) and near(part.Orientation,Vector3.new(10,20,30)),"Position moves CFrame and keeps the turn")
part.CFrame=CFrame.new(7,8,9)*CFrame.fromOrientation(math.rad(15),math.rad(25),0)
assert(near(part.Position,Vector3.new(7,8,9)) and near(part.Orientation,Vector3.new(15,25,0)),"CFrame sets Position and Orientation")
local attachment=Instance.new("Attachment")
attachment.Orientation=Vector3.new(0,90,0)
assert(near(attachment.CFrame.LookVector,Vector3.new(-1,0,0)),"an attachment turns too")
local turns={
 {name="CFrame",value=CFrame.new(1,1,1),seen="CFrame, Position, Orientation, Rotation"},
 {name="Position",value=Vector3.new(0,45,0),seen="CFrame, Position, Orientation, Rotation"},
 {name="Position",value=Vector3.new(0,45,0),seen=""},
 {name="Orientation",value=Vector3.new(0,45,0),seen="CFrame, Position, Orientation, Rotation"},
 {name="Rotation",value=Vector3.new(0,30,0),seen="CFrame, Position, Orientation, Rotation"},
 {name="CFrame",value=part.CFrame,seen="CFrame, Position, Orientation, Rotation"},
}
for index,turn in turns do
 local name,names=turn.name,{}
 local connection=part.Changed:Connect(function(changed) if changed~="AssemblyCenterOfMass" then table.insert(names,changed) end end)
 part[name]=turn.value
 task.wait()
 connection:Disconnect()
 local seen=table.concat(names,", ")
 assert(seen==turn.seen,index..". "..name.." reports "..seen)
end
return true
]==]
