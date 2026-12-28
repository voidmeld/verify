--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-content-text"

it(
	"text content follows plain and rich text mutations without a layout pass",
	Client.matches("Text", "ui-content-text", 1200, { probe })
)

return nil
