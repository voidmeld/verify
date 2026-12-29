--!strict

local Test = require "./harness"
local Client = require "./client-probe"

local probes = { require "./fixtures/ui-text-scale-properties", require "./fixtures/ui-render-layout" }

Test.it(
	"layout property changes match native conformance assertions",
	Client.matches("Layout", "ui-layout-boundaries", 600, probes)
)

return nil
