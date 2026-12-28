--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-selection-scroll"

it(
	"selection scrolls enabled ancestors in screen pixels",
	Client.matches("Text", "ui-selection-scroll", 1200, { probe })
)

return nil
