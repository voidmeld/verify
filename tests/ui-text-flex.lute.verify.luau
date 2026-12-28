--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-text-flex"

it("flexed text matches the same native conformance assertions", Client.matches("Text", "ui-text-flex", 240, { probe }))

return nil
