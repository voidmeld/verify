--!strict

return [==[
local run=game:GetService("RunService")
local client=run:IsClient()
local trial,ran=Instance.new("BindableEvent"),false
trial.Event:Connect(function() ran=true end)
trial:Fire()
local immediate=ran
local phases=if client
 then {"RenderStepped","PreRender","PreAnimation","Stepped","PreSimulation","PostSimulation","Heartbeat"}
 else {"PreAnimation","Stepped","PreSimulation","PostSimulation","Heartbeat"}
local expected=if client then {
 RenderStepped="spawn, end, PreRender, defer, nested, PreAnimation, Stepped, PreSimulation, PostSimulation, delay, wait, Heartbeat, defer in delay",
 PreRender="spawn, end, defer, nested, PreAnimation, Stepped, PreSimulation, PostSimulation, delay, wait, Heartbeat, defer in delay, RenderStepped",
 PreAnimation="spawn, end, defer, nested, Stepped, PreSimulation, PostSimulation, delay, wait, Heartbeat, defer in delay, RenderStepped, PreRender",
 Stepped="spawn, end, PreSimulation, defer, nested, PostSimulation, delay, wait, Heartbeat, defer in delay, RenderStepped, PreRender, PreAnimation",
 PreSimulation="spawn, end, defer, nested, PostSimulation, delay, wait, Heartbeat, defer in delay, RenderStepped, PreRender, PreAnimation, Stepped",
 PostSimulation="spawn, end, defer, nested, delay, wait, Heartbeat, defer in delay, RenderStepped, PreRender, PreAnimation, Stepped, PreSimulation",
 Heartbeat="spawn, end, defer, nested, RenderStepped, PreRender, PreAnimation, Stepped, PreSimulation, PostSimulation, delay, wait",
} else {
 PreAnimation="spawn, end, defer, nested, Stepped, PreSimulation, PostSimulation, delay, wait, Heartbeat, defer in delay",
 Stepped="spawn, end, PreSimulation, defer, nested, PostSimulation, delay, wait, Heartbeat, defer in delay, PreAnimation",
 PreSimulation="spawn, end, defer, nested, PostSimulation, delay, wait, Heartbeat, defer in delay, PreAnimation, Stepped",
 PostSimulation="spawn, end, defer, nested, delay, wait, Heartbeat, defer in delay, PreAnimation, Stepped, PreSimulation",
 Heartbeat="spawn, end, defer, nested, PreAnimation, Stepped, PreSimulation, PostSimulation, delay, wait",
}
if not immediate then
 for name,text in expected do expected[name]=string.gsub(text,"Heartbeat, defer in delay","defer in delay, Heartbeat").."" end
 expected.Heartbeat..=", defer in delay"
end
local waits=if client
 then "RenderStepped, PreRender, defer after RenderStepped, defer after PreRender, PreAnimation, defer after PreAnimation, Stepped, PreSimulation, defer after Stepped, defer after PreSimulation, PostSimulation, defer after PostSimulation, Heartbeat, defer after Heartbeat"
 else "PreAnimation, defer after PreAnimation, Stepped, PreSimulation, defer after Stepped, defer after PreSimulation, PostSimulation, defer after PostSimulation, Heartbeat, defer after Heartbeat"
local tweens=if client
 then "PreRender, tween, defer, defer in tween, PreAnimation, defer, Heartbeat, defer"
 else "PreAnimation, defer, Heartbeat, tween, defer, defer in tween"
local wrong={}
local function measure(label,wanted,record)
 local seen
 for _=1,8 do
  local rows={}
  local complete=false
  local connections=record(function(text) if not complete then table.insert(rows,text) end end,function() complete=true end)
  repeat task.wait() until complete
  for _,connection in connections do connection:Disconnect() end
  seen=table.concat(rows,", ")
  if seen==wanted then return end
 end
 table.insert(wrong,label..": expected "..wanted.."; saw "..seen)
end
for _,origin in phases do
 measure("started in "..origin,expected[origin],function(log,finish)
  local connections,active={},false
  for _,name in phases do
   table.insert(connections,run[name]:Connect(function()
    if name~=origin then
     if active then log(name) end
     return
    end
    if active then finish() return end
    active=true
    task.spawn(log,"spawn")
    task.defer(function() log("defer") task.defer(log,"nested") end)
    task.delay(0,function() log("delay") task.defer(log,"defer in delay") end)
    task.spawn(function() task.wait() log("wait") end)
    log("end")
   end))
  end
  return connections
 end)
end
measure("Signal:Wait",waits,function(log,finish)
 local started
 started=run.Heartbeat:Connect(function()
  started:Disconnect()
  for _,name in phases do
   task.spawn(function()
    run[name]:Wait()
    log(name)
    task.defer(function() log("defer after "..name) if name=="Heartbeat" then finish() end end)
   end)
  end
 end)
 return {started}
end)
measure("a tween",tweens,function(log,finish)
 local value,connections,frames=Instance.new("NumberValue"),{},0
 local tween=game:GetService("TweenService"):Create(value,TweenInfo.new(1),{Value=1})
 table.insert(connections,value.Changed:Connect(function() if frames==3 then log("tween") task.defer(log,"defer in tween") end end))
 for _,name in {"Heartbeat","PreAnimation",client and "PreRender" or nil} do
  table.insert(connections,run[name]:Connect(function()
   if name==(if client then "PreRender" else "PreAnimation") then frames+=1 end
   if frames==4 then tween:Cancel() finish() end
   if frames~=3 then return end
   log(name)
   task.defer(log,"defer")
  end))
 end
 tween:Play()
 return connections
end)
assert(#wrong==0,table.concat(wrong,"\n"))
return (if immediate then "Immediate" else "Deferred").." tasks ran in the measured order"
]==]
