--!strict

return [==[
local run=game:GetService("RunService")
local client=run:IsClient()
local expected=if client
 then {"BindToRenderStep","RenderStepped","PreRender","PreAnimation","Stepped","PreSimulation","PostSimulation","Heartbeat"}
 else {"PreAnimation","Stepped","PreSimulation","PostSimulation","Heartbeat"}
local rank={}
for index,name in expected do rank[name]=index end
local frames,current={},{}
local recording,connections=false,{}
local function saw(name)
 if not recording then return end
 table.insert(current,name)
 if name=="Heartbeat" then table.insert(frames,current);current={} end
end
for name in rank do
 if name=="BindToRenderStep" then run:BindToRenderStep("VerifyFrameOrder",200,function() saw(name) end)
 else table.insert(connections,run[name]:Connect(function() saw(name) end)) end
end
run.Heartbeat:Wait()
task.wait()
recording=true
while #frames<60 do task.wait() end
recording=false
for _,connection in connections do connection:Disconnect() end
if client then run:UnbindFromRenderStep("VerifyFrameOrder") end
local complete,wrong=0,{}
for _,frame in frames do
 local last=0
 for _,name in frame do
  if rank[name]<=last then table.insert(wrong,table.concat(frame," > ")) break end
  last=rank[name]
 end
 if #frame==#expected then complete+=1 end
end
assert(#wrong==0,"frame order: "..tostring(wrong[1]))
assert(complete>=45,"only "..complete.." of 60 frames ran every signal")
return table.concat(expected," > ")
]==]
