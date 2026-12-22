--!strict

local function run<T>(items: { T }, body: (T) -> ())
	local failures: { string } = {}
	for _, item in items do
		local ok, failure = pcall(function(): nil
			body(item)
			return nil
		end)
		if not ok then
			table.insert(failures, tostring(failure))
		end
	end
	if #failures > 0 then
		error(table.concat(failures, "\n"), 0)
	end
end

return { run = run }
