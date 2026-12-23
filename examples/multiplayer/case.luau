--!strict

local Core = require "../../src/core"
local Input = require("../../src/roblox").inputHost

local function empty(value: unknown): nil
	assert(value == nil)
	return nil
end
local counter = Core.operation {
	kind = "query",
	name = "counter",
	input = empty,
	output = function(value: unknown): number
		assert(type(value) == "number")
		return value
	end,
}
local button = Core.operation {
	kind = "query",
	name = "button",
	input = empty,
	output = function(value: unknown): { x: number, y: number }
		local fields = Core.shape.record(value, "button")
		assert(type(fields.x) == "number" and type(fields.y) == "number")
		return { x = fields.x, y = fields.y }
	end,
}
local function isOne(value: number): boolean
	return value == 1
end

return function(sleep: (number) -> (), limitations: { string }): Core.NamedCase
	return {
		id = "multiplayer-ui",
		name = "UI reaches server and second client",
		timeoutSeconds = 30,
		limitations = limitations,
		run = function(context: Core.Context)
			local pos = context:perform("client-1", button, nil)
			context:perform("client-1", Input.pointer, { x = pos.x, y = pos.y, button = "left", down = true })
			sleep(0.1)
			context:perform("client-1", Input.pointer, { x = pos.x, y = pos.y, button = "left", down = false })
			context:await("server", counter, nil, isOne, 0.05)
			context:await("client-2", counter, nil, isOne, 0.05)
			context:checkpoint("client-1", "shared-state-1")
			context:checkpoint("client-2", "shared-state-2")
		end,
	}
end
