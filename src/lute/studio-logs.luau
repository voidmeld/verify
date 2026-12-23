--!strict

local source = [==[
local RS=game:GetService('ReplicatedStorage') local srv=game:GetService('RunService'):IsServer() local name=if srv then 'VerifyEngineLogsServer' else 'VerifyEngineLogsClient'
if RS:FindFirstChild(name) then return 'logging' end
local logs,rows=game:GetService('LogService'),{}
local function receive(m,k) k=tostring(k) if k~='Enum.MessageType.MessageError' and k~='Enum.MessageType.MessageWarning' then return end local s,l=string.match(m,'^(.-):(%d+):') local lg=string.match(m,'^%[Roblox%]%[([^%]]+)%]') if lg then s,l=lg,nil end local r=s and string.match(s,'^([^%.:/]+)') if r=='CorePackages' or r=='CoreGui' or r=='ScriptContext' or r=='Script Context' then return end table.insert(rows,{message=m,kind=k,source=s,line=tonumber(l),actor=if srv then 'server' else 'client'}) end
for _,e in logs:GetLogHistory() do receive(e.message,e.messageType) end
logs.MessageOut:Connect(receive)
local function drain() task.wait() local out=rows rows={} return out end
local ld=Instance.new('BindableFunction') ld.Name=name ld.Parent=RS
if srv then local rm=Instance.new('RemoteFunction') rm.Name='VerifyEngineLogs' rm.Parent=RS local function collect() local out=drain() for _,p in game:GetService('Players'):GetPlayers() do for _,row in rm:InvokeClient(p) do row.actor='client-'..p.UserId table.insert(out,row) end end return out end ld.OnInvoke=collect rm.OnServerInvoke=function() return collect() end else local rm=RS:WaitForChild('VerifyEngineLogs',10) assert(rm,'server log collector is unavailable') rm.OnClientInvoke=drain ld.OnInvoke=function() return rm:InvokeServer() end end
return 'logging'
]==]

local drain =
	"function() local RS = game:GetService('ReplicatedStorage'); local name = if game:GetService('RunService'):IsServer() then 'VerifyEngineLogsServer' else 'VerifyEngineLogsClient'; return RS:WaitForChild(name, 10):Invoke() end"

local install = "local created = {}; for _, spec in {{'Script', game:GetService('ServerScriptService')}, {'LocalScript', game:GetService('StarterPlayer').StarterPlayerScripts}} do if spec[2]:FindFirstChild('VerifyEngineLogCollector') == nil then local script = Instance.new(spec[1]); table.insert(created, script); script.Name = 'VerifyEngineLogCollector'; script.Source = "
	.. string.format("%q", source)
	.. "; script.Capabilities = SecurityCapabilities.new(Enum.SecurityCapability.Basic, Enum.SecurityCapability.RunServerScript, Enum.SecurityCapability.RunClientScript, Enum.SecurityCapability.AccessOutsideWrite, Enum.SecurityCapability.Logging, Enum.SecurityCapability.RemoteEvent, Enum.SecurityCapability.Players, Enum.SecurityCapability.CreateInstances); script.Sandboxed = true; script.Parent = spec[2] end end"

return { source = source, drain = drain, install = install .. " return 'installed'", installTemporary = install }
