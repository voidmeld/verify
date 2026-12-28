--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-text-clipping"

it(
	"text clipping matches the same native conformance assertions",
	Client.matches("Text", "ui-text-clipping", 1200, { probe })
)

return nil
