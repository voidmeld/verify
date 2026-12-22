--!strict

local process = require "@std/process"

return function(name: string)
	local program = string.match(process.args[1], "([^/\\]+)$")
	if program == name or program == name .. ".luau" then
		error(name .. " is a part of the native checks; run lute run tools/native-conformance.luau", 0)
	end
end
