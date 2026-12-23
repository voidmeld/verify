--!strict
local function run<T>(items: { T }, body: (T) -> ())
	local failures: { string } = {}
	for _, item in items do
		local ok, err = pcall(body, item)
		if not ok then
			failures[#failures + 1] = tostring(err)
		end
	end
	if #failures > 0 then
		error(table.concat(failures, "\n"), 0)
	end
end
return { run = run }
