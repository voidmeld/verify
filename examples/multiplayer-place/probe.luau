--!strict

local Core = require "../../src/core"

export type Request = { name: string, value: unknown }
export type Probes = { [string]: (value: unknown) -> unknown }

local function show(value: unknown): string
	if type(value) == "string" then
		return value
	end
	if type(value) ~= "table" then
		return tostring(value)
	end
	local keys: { string } = {}
	local parts: { [string]: string } = {}
	for key, item in value do
		local label = if type(key) == "number" then ("%04d"):format(key) else tostring(key)
		table.insert(keys, label)
		parts[label] = (if type(key) == "number" then "" else tostring(key) .. "=") .. show(item)
	end
	table.sort(keys)
	local out: { string } = {}
	for _, key in keys do
		table.insert(out, parts[key])
	end
	return "{" .. table.concat(out, ", ") .. "}"
end

local operation = Core.operation {
	kind = "query",
	name = "probe",
	input = function(value: unknown): Request
		local fields = Core.shape.record(value, "probe")
		assert(type(fields.name) == "string", "a probe needs a name")
		return { name = fields.name, value = fields.value }
	end,
	output = function(value: unknown): string
		assert(type(value) == "string", "a probe answers with text")
		return value
	end,
}

local function endpoint(probes: Probes)
	return Core.bindOperation(operation, function(request: Request): string
		local probe = assert(probes[request.name], "unknown probe " .. request.name)
		return show(probe(request.value))
	end)
end

return { show = show, operation = operation, endpoint = endpoint }
