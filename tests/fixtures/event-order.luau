--!strict

return [==[
local CollectionService=game:GetService("CollectionService")
local rows={}
local function log(text) table.insert(rows,text) end
local wrong={}
local trial,ran=Instance.new("BindableEvent"),false
trial.Event:Connect(function() ran=true end)
trial:Fire()
local immediate=ran
local behavior=if immediate then "Immediate" else "Deferred"
local function same(label,expected)
 if not immediate then task.wait(.1) end
 local seen=table.concat(rows," | ")
 table.clear(rows)
 if seen~=expected then table.insert(wrong,label..": expected "..expected..", saw "..seen) end
end
local function make(class,name,parent)
 local object=Instance.new(class)
 object.Name=name
 object.Parent=parent
 return object
end

local event=Instance.new("BindableEvent")
event.Event:Connect(function() log("1") end)
event.Event:Once(function() log("once 2") end)
task.spawn(function() event.Event:Wait() log("wait 3") end)
event.Event:Connect(function() log("4") event.Event:Connect(function() log("late") end) end)
local own
own=event.Event:Connect(function() log("5") own:Disconnect() end)
event:Fire()
same("handlers","5 | 4 | wait 3 | once 2 | 1")
event:Fire()
same("handlers connected inside a handler","late | 4 | 1")

local cut=Instance.new("BindableEvent")
local first=cut.Event:Connect(function() log("1") end)
cut.Event:Connect(function() log("2") first:Disconnect() end)
cut.Event:Connect(function() log("3") end)
cut:Fire()
same("a handler disconnected by a newer one","3 | 2")

local box=make("Folder","Box")
local a=make("Folder","A",box)
make("Folder","A1",a)
local b=make("Folder","B",box)
box:AddTag("Q")
a:AddTag("Q")
local ours={[box]=true}
for _,item in box:GetDescendants() do ours[item]=true end
local function tagged() return " "..#CollectionService:GetTagged("Q") end
local connections={}
local function watch(signal,label)
 table.insert(connections,signal:Connect(function(object) if ours[object] then log(label..object.Name..tagged()) end end))
end
watch(workspace.ChildAdded,"child+ ")
watch(workspace.ChildRemoved,"child- ")
watch(workspace.DescendantAdded,"+ ")
watch(workspace.DescendantRemoving,"- ")
watch(game.DescendantAdded,"game+ ")
watch(game.DescendantRemoving,"game- ")
watch(CollectionService:GetInstanceAddedSignal("Q"),"tag+ ")
watch(CollectionService:GetInstanceRemovedSignal("Q"),"tag- ")
for item in ours do
 table.insert(connections,item.AncestryChanged:Connect(function(moved,parent) log("ancestry "..item.Name.." "..moved.Name.." "..tostring(parent)) end))
end
table.insert(connections,box.Changed:Connect(function(name) log("Changed "..name) end))
table.insert(connections,box:GetPropertyChangedSignal("Parent"):Connect(function() log("signal Parent") end))
box.Parent=workspace
same("enter",if immediate
 then "+ Box 0 | game+ Box 0 | tag+ Box 1 | + A 1 | game+ A 1 | tag+ A 2 | + A1 2 | game+ A1 2 | + B 2 | game+ B 2 | child+ Box 2 | ancestry A1 Box Workspace | ancestry A Box Workspace | ancestry B Box Workspace | ancestry Box Box Workspace | Changed Parent | signal Parent"
 else "+ Box 2 | game+ Box 2 | tag+ Box 2 | + A 2 | game+ A 2 | tag+ A 2 | + A1 2 | game+ A1 2 | + B 2 | game+ B 2 | child+ Box 2 | ancestry A1 Box Workspace | ancestry A Box Workspace | ancestry B Box Workspace | ancestry Box Box Workspace | Changed Parent | signal Parent")
box.Parent=nil
same("leave",if immediate
 then "- Box 2 | tag- Box 1 | game- Box 1 | - A 1 | tag- A 0 | game- A 0 | - A1 0 | game- A1 0 | - B 0 | game- B 0 | child- Box 0 | ancestry A1 Box nil | ancestry A Box nil | ancestry B Box nil | ancestry Box Box nil | Changed Parent | signal Parent"
 else "- Box 0 | tag- Box 0 | game- Box 0 | - A 0 | tag- A 0 | game- A 0 | - A1 0 | game- A1 0 | - B 0 | game- B 0 | child- Box 0 | ancestry A1 Box nil | ancestry A Box nil | ancestry B Box nil | ancestry Box Box nil | Changed Parent | signal Parent")
for _,connection in connections do connection:Disconnect() end

local part=Instance.new("Part")
part.Changed:Connect(function(name) log("Changed "..tostring(name)) end)
part:GetPropertyChangedSignal("Transparency"):Connect(function() log("signal Transparency") end)
part.AttributeChanged:Connect(function(name) log("AttributeChanged "..name) end)
part:GetAttributeChangedSignal("X"):Connect(function() log("signal X") end)
part.Transparency=.5
part:SetAttribute("X",1)
same("properties and attributes","Changed Transparency | signal Transparency | AttributeChanged X | signal X")

local value=Instance.new("IntValue")
value.Changed:Connect(function(new) log("Changed "..tostring(new)) end)
value:GetPropertyChangedSignal("Value"):Connect(function() log("signal Value") end)
value:GetPropertyChangedSignal("Name"):Connect(function() log("signal Name") end)
value.Value=4
value.Name="Other"
same("value objects","signal Value | Changed 4 | signal Name")

log(tostring(box).." "..tostring(workspace).." "..part:GetFullName().." "..box:GetFullName())
box.Name=""
log("["..tostring(box).."]")
same("text","Box Workspace Part Box | []")
assert(#wrong==0,table.concat(wrong,"\n"))
return behavior.." signals ran in the measured order"
]==]
