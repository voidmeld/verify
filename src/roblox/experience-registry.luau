--!strict

local Experience = require "../core/operations"

export type Endpoint = {
	run: (payload: unknown, request: Experience.Request) -> unknown,
	requires: { string }?,
}
export type Registry = { actions: { [string]: Endpoint }, queries: { [string]: Endpoint } }

local function capabilities(registry: Registry): { string }
	local names: { string } = {}
	for name in registry.actions do
		table.insert(names, "action:" .. name)
	end
	for name in registry.queries do
		table.insert(names, "query:" .. name)
	end
	return names
end

local function dispatch(registry: Registry, available: { [string]: true }, invocation: Experience.Request): unknown
	local entries = if invocation.kind == "action" then registry.actions else registry.queries
	local operation = entries[invocation.name]
	assert(operation ~= nil, "experience-host: unavailable " .. invocation.kind .. " " .. invocation.name)
	local required: { string } = operation.requires or {}
	for _, capability in required do
		assert(available[capability] == true, "experience-host: unavailable capability " .. capability)
	end
	return operation.run(invocation.payload, invocation)
end

return { capabilities = capabilities, dispatch = dispatch }
