--!strict

export type Reported = { read name: string, read ok: boolean, read detail: string? }

local function parse(raw: unknown): ({ Reported }, { string })
	local rows: { Reported } = {}
	local problems: { string } = {}
	if raw == nil then
		return rows, problems
	elseif type(raw) ~= "table" then
		return rows, { "the reported rows are not a list" }
	end
	for index, value in raw do
		if type(value) ~= "table" then
			table.insert(problems, ("reported row %s is not a table"):format(tostring(index)))
			continue
		end
		local fields: { [string]: unknown } = {}
		for key, item in value do
			if type(key) == "string" then
				fields[key] = item
			end
		end
		local name, ok, detail = fields.name, fields.ok, fields.detail
		if type(name) ~= "string" or name == "" then
			table.insert(problems, ("reported row %s has no name"):format(tostring(index)))
		elseif type(ok) ~= "boolean" then
			table.insert(problems, ("reported row %s needs ok = true or false"):format(name))
		elseif detail ~= nil and type(detail) ~= "string" then
			table.insert(problems, ("reported row %s has a detail that is not text"):format(name))
		else
			table.insert(rows, { name = name, ok = ok, detail = detail })
		end
	end
	table.sort(problems)
	return rows, problems
end

return table.freeze { parse = parse }
