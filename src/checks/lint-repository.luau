--!strict

local fs = require "@std/fs"
local process = require "@std/process"

type Result = { read ok: boolean, read stdout: string, read stderr: string }
type Run = (argv: { string }) -> Result

return function(execute: Run?, present: ((string) -> boolean)?)
	local run: Run = execute or function(argv)
		return process.run(argv)
	end
	local exists = present or fs.exists
	local listed =
		run { "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.luau", "*.lua" }
	assert(listed.ok, listed.stderr)
	local files: { string } = {}
	for file in listed.stdout:gmatch "[^%z]+" do
		if exists(file) then
			table.insert(files, file)
		end
	end
	assert(#files > 0, "No maintained Luau files found")
	local argv = { "lute", "lint", "-c", "lint.config.luau" }
	table.move(files, 1, #files, #argv + 1, argv)
	local result = run(argv)
	if not result.ok or result.stderr ~= "" or result.stdout:find("Error linting file", 1, true) then
		print(result.stdout)
		print(result.stderr)
		error("Lint failed", 0)
	end
	print(("Linted %d maintained files"):format(#files))
end
