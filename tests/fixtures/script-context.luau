--!strict

local SOURCE =
	'--!strict\nscript:SetAttribute(if game:GetService("RunService"):IsClient() then "ranClient" else "ranServer", true)\n'
local ASSERTIONS = [==[
for _,service in {"Workspace","ServerScriptService","ReplicatedStorage","ReplicatedFirst","ServerStorage"} do
 if side=="Client" and (service=="ServerScriptService" or service=="ServerStorage") then continue end
 for _,name in {"Client","Server","DisabledClient","DisabledServer","Override"} do
  local object=assert(game:GetService(service):FindFirstChild(name),service.."."..name)
  local client,modernScript,disabled,label=name:sub(-6)=="Client" or name=="Override",modern or name=="Override",name:sub(1,8)=="Disabled",service.."."..name
  assert(object.ClassName==(if not modernScript and client then "LocalScript" else "Script"),label.." class")
  if object:IsA("Script") then assert(object.RunContext.Name==(if not modernScript then "Legacy" elseif client then "Client" else "Server"),label.." context") end
  local serverLoc=modernScript or service=="Workspace" or service=="ServerScriptService"
  local clientLoc=service=="ReplicatedFirst" or (modernScript and (service=="Workspace" or service=="ReplicatedStorage"))
  assert((object:GetAttribute("ranServer")==true)==(not client and not disabled and serverLoc),label.." server execution")
  assert((object:GetAttribute("ranClient")==true)==(side=="Client" and client and not disabled and clientLoc),label.." client execution")
 end
end
return true
]==]
local SERVICES = { "Workspace", "ServerScriptService", "ReplicatedStorage", "ReplicatedFirst", "ServerStorage" }
local NAMES = { "Client", "Server", "DisabledClient", "DisabledServer" }
local SOURCES: { [string]: string } = { ["run.client.luau"] = SOURCE, ["run.server.luau"] = SOURCE }

local function project(legacy: boolean?)
	local tree: { [string]: unknown } = { ["$className"] = "DataModel" }
	for _, service in SERVICES do
		local node: { [string]: unknown } = { ["$className"] = service }
		for _, name in NAMES do
			local kind = if name:sub(-6) == "Client" then "client" else "server"
			node[name] = {
				["$path"] = "run." .. kind .. ".luau",
				["$properties"] = if name:sub(1, 8) == "Disabled" then { Disabled = true } else nil,
			}
		end
		node.Override = { ["$path"] = "run.server.luau", ["$properties"] = { RunContext = "Client" } }
		tree[service] = node
	end
	return { name = "VerifyScriptContext", emitLegacyScripts = legacy, tree = tree }
end

return table.freeze { project = project, assertions = ASSERTIONS, sources = SOURCES, services = SERVICES, names = NAMES }
