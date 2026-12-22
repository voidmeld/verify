--!strict

local json = require "@std/json"

local SHOWN = 20

local function text(value: json.Value): string
	return if value == nil then "nothing" else json.serialize(value)
end

local function differences(expected: json.Value, actual: json.Value, path: string, found: { string })
	local wanted, got = json.asObject(expected), json.asObject(actual)
	if wanted ~= nil and got ~= nil then
		local keys: { [string]: boolean } = {}
		for _, source in { wanted, got } do
			for key in source do
				if type(key) == "string" then
					keys[key] = true
				end
			end
		end
		local ordered: { string } = {}
		for key in keys do
			table.insert(ordered, key)
		end
		table.sort(ordered)
		for _, key in ordered do
			differences(wanted[key], got[key], path .. "." .. key, found)
		end
		return
	end
	local left, right = json.asArray(expected), json.asArray(actual)
	if left ~= nil and right ~= nil and #left == #right then
		for index = 1, #left do
			differences(left[index], right[index], `{path}[{index}]`, found)
		end
		return
	end
	local before, after = text(expected), text(actual)
	if before ~= after then
		table.insert(found, `{path}: recorded {before}, native {after}`)
	end
end

local function compared(label: string, expected: json.Value, actual: json.Value): { string }
	local found: { string } = {}
	differences(expected, actual, label, found)
	if #found > SHOWN then
		local rest = #found - SHOWN
		found = table.move(found, 1, SHOWN, 1, {})
		table.insert(found, `{label}: {rest} more differences`)
	end
	return found
end

return { compared = compared }
