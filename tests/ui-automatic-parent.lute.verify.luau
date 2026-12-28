--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-automatic-parent"

it(
	"bounded automatic parent sizing matches the same native conformance assertions",
	Client.matches(
		"Grid",
		"ui-automatic-parent",
		6000,
		{ probe },
		{ ui = { measureBounds = false, measureText = false } }
	)
)

return nil
