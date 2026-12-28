--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-aspect-interactions"

it(
	"aspect interactions matches the same native conformance assertions",
	Client.matches("Text", "ui-aspect-interactions", 6000, { probe })
)

return nil
