--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-list-flex"

it("list flex matches the same native conformance assertions", Client.matches("Grid", "ui-list-flex", 240, { probe }))

return nil
