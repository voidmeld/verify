--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-list-spacing"

it(
	"list spacing matches the same native conformance assertions",
	Client.matches("Spacing", "ui-list-spacing", 600, { probe })
)

return nil
