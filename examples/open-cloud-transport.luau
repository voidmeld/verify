--!strict

local process = require "@std/process"
local OpenCloud = require "../src/lute/open-cloud"

local ORIGIN = "https://apis.roblox.com/cloud/v2/"

local request = OpenCloud.transport {
	headers = function(_call: OpenCloud.Call): { [string]: string }
		local key = process.env["OPEN_CLOUD_API_KEY"]
		assert(key ~= nil and key ~= "", "OPEN_CLOUD_API_KEY is not set in this process")
		return { ["x-api-key"] = key }
	end,
}

local function authorize(call: OpenCloud.Call): OpenCloud.Authorization
	if string.sub(call.url, 1, #ORIGIN) ~= ORIGIN then
		return { ok = false, reason = "request leaves the Open Cloud origin" }
	end
	return { ok = true, reason = nil }
end

return { request = request, authorize = authorize }
