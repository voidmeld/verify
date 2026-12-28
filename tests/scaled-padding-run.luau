--!strict

local Test = require "./harness"
local Client = require "./client-probe"

local function run(source: string): Test.Body
	return Client.matches("ScaledPadding", "ui-automatic-scaled-padding", 240, { source }, { input = true })
end

return run
