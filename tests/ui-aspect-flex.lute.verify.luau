--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-aspect-flex"

it(
	"aspect flex matches the same native conformance assertions",
	Client.matches("Text", "ui-aspect-flex", 6000, { probe })
)

return nil
