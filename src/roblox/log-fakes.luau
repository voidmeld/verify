--!strict
local Env = require "./environment-types"
local Enum = require "./datatypes/enum"

export type Entry = { message: string, messageType: Enum.EnumItem, timestamp: number }

local function attach(
	env: Env.Environment,
	messageTypes: Enum.EnumFamily,
	service: () -> Env.Instance
): (string, string) -> ()
	local history: { Entry }, delivering = {}, false
	env.fake("LogService.GetLogHistory", function(): { Entry }
		local out: { Entry } = {}
		for _, e in history do
			out[#out + 1] = table.clone(e)
		end
		return out
	end)
	env.fake("LogService.ClearOutput", function()
		table.clear(history)
	end)
	return function(kind: string, message: string)
		if delivering then
			return
		end
		local mt = messageTypes[if kind == "error"
			then "MessageError"
			elseif kind == "warn" then "MessageWarning"
			else "MessageOutput"]
		history[#history + 1] = { message = message, messageType = mt, timestamp = env.now() }
		if #history > 512 then
			table.remove(history, 1)
		end
		delivering = true
		local ok, err = pcall(env.fire, service(), "MessageOut", message, mt)
		delivering = false
		if not ok then
			error(err, 0)
		end
	end
end

return { attach = attach }
