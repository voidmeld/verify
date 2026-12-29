--!strict

local Brief = require "../brief"
local Clock = require "./manual-clock"
local Core = require "../../src/core"
local Experience = require "../../src/core/operations"

local ask = Core.operation {
	kind = "query",
	name = "answer",
	input = Brief.nothing,
	output = function(value: unknown): number
		assert(type(value) == "number", "expected a number")
		return value
	end,
}

local function host(clock: Clock.Clock, silent: { [string]: boolean }, seen: { number }?): Experience.Host
	return {
		name = "memory",
		capabilities = { "query:answer" },
		environment = { runtime = "memory" },
		now = clock.now,
		sleep = clock.sleep,
		invoke = function(request)
			if seen ~= nil then
				table.insert(seen, request.deadline)
			end
			if silent[request.actor] then
				while clock.now() < request.deadline do
					clock.sleep(0.5)
				end
				error("no answer from " .. request.actor, 0)
			end
			clock.sleep(0.1)
			return 7
		end,
	}
end

return { ask = ask, host = host }
