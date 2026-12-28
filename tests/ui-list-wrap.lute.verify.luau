--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = require "./fixtures/ui-list-wrap"

it("list wrap matches the same native conformance assertions", Client.matches("Text", "ui-list-wrap", 6000, { probe }))

return nil
