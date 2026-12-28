--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-text-line-height"

it(
	"scaled multiline text accumulates native raster heights",
	Client.matches("Text", "ui-text-line-height", 1200, { probe })
)

return nil
