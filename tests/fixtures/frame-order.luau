--!strict

return [==[
local run=game:GetService("RunService"); local client=run:IsClient()
local expected=if client then {"BindToRenderStep","RenderStepped","PreRender","PreAnimation","Stepped","PreSimulation","PostSimulation","Heartbeat"} else {"PreAnimation","Stepped","PreSimulation","PostSimulation","Heartbeat"}
local rank={}; for i,n in expected do rank[n]=i end
local frames,current,recording,connections={},{},false,{}
local function saw(n) if not recording then return end; table.insert(current,n); if n=="Heartbeat" then table.insert(frames,current); current={} end end
for n in rank do
 if n=="BindToRenderStep" then run:BindToRenderStep("VerifyFrameOrder",200,function() saw(n) end)
 else table.insert(connections,run[n]:Connect(function() saw(n) end)) end
end
run.Heartbeat:Wait(); task.wait(); recording=true; while #frames<60 do task.wait() end; recording=false
for _,c in connections do c:Disconnect() end; if client then run:UnbindFromRenderStep("VerifyFrameOrder") end
local complete,wrong=0,{}
for _,f in frames do
 local last=0; for _,n in f do if rank[n]<=last then table.insert(wrong,table.concat(f," > ")); break end; last=rank[n] end
 if #f==#expected then complete+=1 end
end
assert(#wrong==0,"frame order: "..tostring(wrong[1])); assert(complete>=45,"only "..complete.." of 60 frames ran every signal")
return table.concat(expected," > ")
]==]
