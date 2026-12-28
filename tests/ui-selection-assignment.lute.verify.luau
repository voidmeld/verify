--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-selection-assignment"

it(
	"native selection assignment accepts hidden and unselectable targets",
	Client.matches("Text", "ui-selection-assignment", 1200, { probe }, { ui = { selection = "native" } })
)

return nil
