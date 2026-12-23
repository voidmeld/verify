--!strict

local Attach = require "./studio-attach"
local Reply = require "./studio-reply"

local INVALID = "Studio device must be a simulator device id such as hd_1080"
local SCRIPT =
	"local c,t=workspace.CurrentCamera,os.clock() while(c==nil or c.ViewportSize.X<=1 or c.ViewportSize.Y<=1)and os.clock()-t<10 do task.wait(0.1) c=workspace.CurrentCamera end if c==nil or c.ViewportSize.X<=1 or c.ViewportSize.Y<=1 then return 'verify-studio-viewport:'..(if c then tostring(c.ViewportSize) else 'none') end local s=game:GetService('StudioDeviceSimulatorService') s:SetDeviceAsync(%q) return 'verify-studio-device:'..tostring(s:GetDeviceAsync())"

local function valid(device: string): boolean
	return string.match(device, "^[%w_]+$") ~= nil
end

local function apply(session: Attach.Session, device: string)
	assert(valid(device), INVALID)
	local configured = session.execute("Edit", SCRIPT:format(device))
	assert(configured.ok, configured.detail)
	local reply = Reply.texts(configured.result)
	local viewport = string.match(reply, "verify%-studio%-viewport:([^\n]*)")
	assert(
		viewport == nil,
		"Studio has no usable game viewport ("
			.. tostring(viewport)
			.. "); its window may be minimized, its display asleep, or its saved layout broken"
	)
	assert(
		string.find(reply, "verify-studio-device:" .. device, 1, true),
		"Studio did not acknowledge device " .. device
	)
end

return { apply = apply, valid = valid, INVALID = INVALID }
