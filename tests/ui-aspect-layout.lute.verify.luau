--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-aspect-layout"

it(
	"aspect layout matches the same native conformance assertions",
	Client.matches("Text", "ui-aspect-layout", 6000, { probe })
)

return nil
