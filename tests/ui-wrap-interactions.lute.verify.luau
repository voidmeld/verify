--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-wrap-interactions"

it(
	"wrap interactions matches the same native conformance assertions",
	Client.matches("Text", "ui-wrap-interactions", 6000, { probe })
)

return nil
