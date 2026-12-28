--!strict
local process = require "@std/process"
process.exit(require("../src/checks").bloatCli(process.args))
