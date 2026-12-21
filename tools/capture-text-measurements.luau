--!strict

local fs = require "@std/fs"
local process = require "@std/process"

local directory = process.args[2]
assert(directory and #process.args == 2, "usage: lute run tools/capture-text-measurements.luau <capture-directory>")
assert(not fs.exists(directory), "text measurement capture directory exists")
fs.createDirectory(directory, { makeParents = true })
require "./native-text-metrics"(directory)
