--!strict

export type Rows = { order: { string }, values: { [string]: string } }

local function parse(text: string): Rows
	local rows: Rows = { order = {}, values = {} }
	for _, line in string.split(text, "\n") do
		local name, value = string.match(line, "^([^\t]+)\t(.*)$")
		if name ~= nil and value ~= nil then
			table.insert(rows.order, name)
			rows.values[name] = value
		end
	end
	return rows
end

local function compare(simulated: Rows, native: Rows): ({ string }, { string }, { string })
	local same: { string } = {}
	local different: { string } = {}
	local measured: { string } = {}
	for _, name in native.order do
		local expected, observed = simulated.values[name], native.values[name]
		if expected == nil then
			table.insert(measured, ("%s: Studio %s"):format(name, observed))
		elseif expected == observed then
			table.insert(same, name)
		else
			table.insert(different, ("%s: simulated %s, Studio %s"):format(name, expected, observed))
		end
	end
	for _, name in simulated.order do
		if native.values[name] == nil then
			table.insert(different, ("%s: simulated %s, Studio did not report it"):format(name, simulated.values[name]))
		end
	end
	return same, different, measured
end

return { parse = parse, compare = compare }
