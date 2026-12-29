--!strict
local Attach = require "./studio-attach"
local Common = require "./studio-common"
local Viewport = require "./studio-viewport"

local BEGIN = [=[
local logs = game:GetService("LogService")
assert(not logs:FindFirstChild(name), "previous scenario still active")
local finish = Instance.new("BindableFunction")
finish.Name = name
local camera = if client then assert(workspace.CurrentCamera) else nil
local saved = {}
if camera then
    for _, key in {"CameraType","CameraSubject","FieldOfViewMode","FieldOfView","CFrame","Focus"} do
        table.insert(saved,{key,camera[key]})
    end
end
local lines = {}
local hook = logs.MessageOut:Connect(function(message,kind)
    table.insert(lines, tostring(kind) .. " " .. message)
end)
finish.OnInvoke = function(id)
    assert(id == run)
    if camera then
        workspace.CurrentCamera = camera
        for _, pair in saved do camera[pair[1]] = pair[2] end
    end
    task.wait()
    hook:Disconnect()
    finish.Parent = nil
    task.defer(function() finish:Destroy() end)
    return game:GetService("HttpService"):JSONEncode({run=run,console=table.concat(lines,"\n")})
end
finish.Parent = logs
return "open|" .. run
]=]
local END = 'return game:GetService("LogService")[name]:Invoke(run)'

local function command(session: Attach.Session, context: string, source: string): string
	local response = session.execute(context, source)
	assert(response.ok and response.text, Common.describe(context, response))
	return response.text
end

local function open(session: Attach.Session, id: string, view: Viewport.Viewport?): () -> string
	local function prefix(context: string): string
		return ('local run, name = %q, "VerifyScenarioScope%s"\n'):format(id, context)
	end
	local contexts = { "Server", "Client" }
	for _, context in contexts do
		local client = context == "Client"
		local check = if client and view then Viewport.check(view) else ""
		local source = prefix(context) .. "local client = " .. tostring(client) .. "\n" .. check .. "\n" .. BEGIN
		assert(command(session, context, source) == "open|" .. id, "scenario scope did not open on " .. context)
	end
	return function(): string
		local parts: { string } = {}
		for _, context in contexts do
			local record = Common.parseRecord(command(session, context, prefix(context) .. END))
			assert(
				record and record.run == id and type(record.console) == "string",
				"invalid scenario console on " .. context
			)
			if record.console ~= "" then
				table.insert(parts, "[" .. context .. "] " .. record.console)
			end
		end
		return table.concat(parts, "\n")
	end
end
return { open = open, command = command }
