--!strict

local Arguments = require "./remote-arguments"
local Core = require "../core"
local Native = require "./experience-host"
local Types = require "./place-types"

type Instance = Types.Instance
export type Actor = { actor: string, run: (body: () -> ...unknown, seconds: number?) -> ...unknown }
export type Options = {
	executor: string,
	environment: { [string]: string },
	server: Actor,
	clients: { Actor },
	registryOf: (actor: Actor) -> Native.Registry?,
	resolve: (actor: string) -> Actor,
	capabilities: { string },
	capture: ((actor: string, checkpoint: string) -> { Core.Artifact })?,
	now: () -> number,
	sleep: (seconds: number) -> (),
	frameSeconds: number,
}

local function same(object: Instance): Instance?
	return object
end

local function host(options: Options): (Core.CaseHost, (client: Actor) -> ())
	local capabilities = table.clone(options.capabilities)
	local registries: { [Actor]: Native.Registry } = {}
	setmetatable(registries, { __mode = "ks" })
	local function registryFor(actor: Actor): Native.Registry
		local registry = registries[actor]
		if registry == nil then
			registry = options.registryOf(actor) or { actions = {}, queries = {} }
			registries[actor] = registry
		end
		return registry
	end
	local function advertise(actor: Actor)
		local registry = registryFor(actor)
		local function add(kind: string, entries: { [string]: Native.Endpoint })
			for name in entries do
				for _, capability in { kind .. ":" .. name, actor.actor .. ":" .. kind .. ":" .. name } do
					if not table.find(capabilities, capability) then
						table.insert(capabilities, capability)
					end
				end
			end
		end
		add("action", registry.actions)
		add("query", registry.queries)
	end
	advertise(options.server)
	for _, client in options.clients do
		advertise(client)
	end
	if options.capture then
		table.insert(capabilities, "capture")
	end
	table.sort(capabilities)
	local made: Core.CaseHost = {
		name = options.executor,
		capabilities = capabilities,
		environment = options.environment,
		now = options.now,
		sleep = options.sleep,
		capture = options.capture,
		invoke = function(request: Core.OperationRequest): unknown
			local actor = options.resolve(request.actor)
			local registry = registryFor(actor)
			local entries = if request.kind == "action" then registry.actions else registry.queries
			local endpoint = entries[request.name]
			if endpoint == nil then
				error(("%s has no %s %s"):format(request.actor, request.kind, request.name), 0)
			end
			local payload = Arguments.pack(request.payload)
			local result = Arguments.pack(actor.run(function(): unknown
				local value = Arguments.unpack(payload, same)
				return endpoint.run(value, request)
			end, math.max(request.deadline - options.now(), options.frameSeconds)))
			local value = Arguments.unpack(result, same)
			return value
		end,
		close = function() end,
	}
	return made, function(client: Actor)
		advertise(client)
		table.sort(capabilities)
	end
end

return { host = host }
