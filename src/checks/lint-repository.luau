--!strict

local fs = require "@std/fs"
local process = require "@std/process"

return function()
	local listed =
		process.run { "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.luau", "*.lua" }
	assert(listed.ok, listed.stderr)
	local files: { string } = {}
	for file in listed.stdout:gmatch "[^%z]+" do
		if fs.exists(file) then
			table.insert(files, file)
		end
	end
	assert(#files > 0, "No maintained Luau files found")
	for start = 1, #files, 100 do
		local finish = math.min(start + 99, #files)
		local argv = { "lute", "lint", "--sequential", "--verbose", "-c", "lint.config.luau" }
		table.move(files, start, finish, #argv + 1, argv)
		local result = process.run(argv)
		if not result.ok or result.stderr ~= "" or result.stdout:find("Error linting file", 1, true) then
			print(result.stdout)
			print(result.stderr)
			error("Lint failed in batch starting at " .. files[start], 0)
		end
		local applied = 0
		for _ in result.stdout:gsub("\r\n", "\n"):gmatch "\nApplying lint rules\n" do
			applied += 1
		end
		assert(applied == finish - start + 1, "Lint skipped maintained files in batch starting at " .. files[start])
	end
	print(("Linted %d maintained files"):format(#files))
end
