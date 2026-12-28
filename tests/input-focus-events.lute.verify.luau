--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/input-focus-events"

it(
	"focus transfers and releases match native service event ordering",
	Client.matches("Text", "input-focus-events", 240, { probe })
)

return nil
