--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-auto-constraints"

it(
	"automatic size constraints match the same native conformance assertions",
	Client.matches("Text", "ui-auto-constraints", 240, { probe })
)

return nil
