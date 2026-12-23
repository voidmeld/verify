--!strict

local Shape = require "../core/shape"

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
			problems[#problems + 1] = ("reported row %s is not a table"):format(tostring(index))
			continue
		end
		local fields = Shape.stringFields(value)
		local name, ok, detail = fields.name, fields.ok, fields.detail
		if type(name) ~= "string" or name == "" then
			problems[#problems + 1] = ("reported row %s has no name"):format(tostring(index))
		elseif type(ok) ~= "boolean" then
			problems[#problems + 1] = ("reported row %s needs ok = true or false"):format(name)
		elseif detail ~= nil and type(detail) ~= "string" then
			problems[#problems + 1] = ("reported row %s has a detail that is not text"):format(name)
		else
			rows[#rows + 1] = { name = name, ok = ok, detail = detail }
		end
	end
	table.sort(problems)
	return rows, problems
end

return table.freeze { parse = parse }
