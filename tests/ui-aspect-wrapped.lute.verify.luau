--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-aspect-wrapped"

it(
	"wrapped aspect matches the same native conformance assertions",
	Client.matches("Text", "ui-aspect-wrapped", 6000, { probe })
)

return nil
