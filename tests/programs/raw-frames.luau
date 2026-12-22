--!strict

local fs = require "@std/fs"
local process = require "@std/process"

local output = assert(process.args[2], "missing output path")
local size = assert(tonumber(process.args[3]), "missing frame size")
local values = assert(process.args[4], "missing frame values")
local bytes: { string } = {}
for value in values:gmatch "%d+" do
	table.insert(bytes, string.rep(string.char(assert(tonumber(value))), size))
end
fs.writeStringToFile(output, table.concat(bytes))
