--!strict

local SourceScan = require "../../src/checks/source-scan"

local function isFile(path: string): boolean
	return string.match(path, "%.%a+$") ~= nil
end

return function(tree: { [string]: { string } }): SourceScan.Host
	return {
		exists = function(path: string): boolean
			return tree[path] ~= nil or isFile(path)
		end,
		kind = function(path: string): string
			return if tree[path] ~= nil then "dir" elseif isFile(path) then "file" else "other"
		end,
		children = function(path: string): { string }
			return tree[path] or {}
		end,
	}
end
