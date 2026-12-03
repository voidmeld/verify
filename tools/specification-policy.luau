--!strict

local create = require "../src/checks/specification-lint"
local Consumer = require "../src/consumer"
return create(Consumer.roblox, false)
