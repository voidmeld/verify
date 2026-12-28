--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-legacy-text"

it(
	"legacy text matches the same native conformance assertions",
	Client.matches("Text", "ui-legacy-text", 240, { probe, require "./fixtures/ui-text-height-limits" })
)

return nil
