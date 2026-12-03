--!strict

local create = require "../src/checks/boundary-lint"
local config = require "./checks-config"
return create { config.boundary }
