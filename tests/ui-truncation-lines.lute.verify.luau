--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-truncation-lines"

it(
	"wrapped and unwrapped truncation retains native line bounds",
	Client.matches("Text", "ui-truncation-lines", 1200, { probe })
)

return nil
