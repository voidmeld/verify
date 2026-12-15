--!strict

local fs = require "@std/fs"
local SourceScan = require "./source-scan"

local host: SourceScan.Host = {
	exists = fs.exists,
	kind = function(path)
		return fs.metadata(path).type
	end,
	children = function(path)
		local names: { string } = {}
		for _, entry in fs.listDirectory(path) do
			table.insert(names, entry.name)
		end
		return names
	end,
}

return host
