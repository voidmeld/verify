--!strict
local Experience = require "../core/operations"
export type Endpoint = { run: (payload: unknown, request: Experience.Request) -> unknown, requires: { string }? }
export type Registry = { actions: { [string]: Endpoint }, queries: { [string]: Endpoint } }

local function capabilities(registry: Registry): { string }
	local names: { string } = {}
	for name in registry.actions do
		names[#names + 1] = "action:" .. name
	end
	for name in registry.queries do
		names[#names + 1] = "query:" .. name
	end
	return names
end

local function dispatch(registry: Registry, available: { [string]: true }, inv: Experience.Request): unknown
	local entries = if inv.kind == "action" then registry.actions else registry.queries
	local op = assert(entries[inv.name], "experience-host: unavailable " .. inv.kind .. " " .. inv.name)
	for _, cap in op.requires or {} do
		assert(available[cap] == true, "experience-host: unavailable capability " .. cap)
	end
	return op.run(inv.payload, inv)
end

return { capabilities = capabilities, dispatch = dispatch }
