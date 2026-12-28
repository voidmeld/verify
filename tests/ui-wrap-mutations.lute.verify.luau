--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-wrap-mutations"

it(
	"wrap mutations matches the same native conformance assertions",
	Client.matches("Text", "ui-wrap-mutations", 6000, { probe })
)

return nil
