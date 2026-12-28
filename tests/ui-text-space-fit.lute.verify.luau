--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-text-space-fit"

it(
	"unwrapped labels fit the final space gap without changing service bounds",
	Client.matches("Text", "ui-text-space-fit", 1200, { probe })
)

return nil
