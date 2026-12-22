--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local task = require "@std/task"

local directory = assert(process.args[2], "meet needs a directory")
local name = assert(process.args[3], "meet needs a name")
local party = assert(tonumber(process.args[4]), "meet needs a party size")

fs.writeStringToFile(`{directory}/{name}.here`, name)
local present = 0
while present < party do
	present = 0
	for _, entry in fs.listDirectory(directory) do
		if string.find(entry.name, "%.here$") ~= nil then
			present += 1
		end
	end
	task.wait(0.01)
end
