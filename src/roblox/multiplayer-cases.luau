--!strict

local Arguments = require "./remote-arguments"
local Core = require "../core"
local Registries = require "./experience-registry"
local Types = require "./place-types"

type Instance = Types.Instance
export type Actor = { actor: string, run: (body: () -> ...unknown, seconds: number?) -> ...unknown }
export type Options = {
	executor: string,
	environment: { [string]: string },
	server: Actor,
	clients: { Actor },
	registryOf: (actor: Actor) -> Registries.Registry?,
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
	local available: { [string]: true } = {}
	for _, capability in capabilities do
		available[capability] = true
	end
	local registries: { [Actor]: Registries.Registry } = {}
	setmetatable(registries, { __mode = "ks" })
	local function registryFor(actor: Actor): Registries.Registry
		local registry = registries[actor]
		if registry == nil then
			registry = options.registryOf(actor) or { actions = {}, queries = {} }
			registries[actor] = registry
		end
		return registry
	end
	local function advertise(actor: Actor)
		for _, name in Registries.capabilities(registryFor(actor)) do
			for _, capability in { name, actor.actor .. ":" .. name } do
				if not available[capability] then
					available[capability] = true
					table.insert(capabilities, capability)
				end
			end
		end
	end
	advertise(options.server)
	for _, client in options.clients do
		advertise(client)
	end
	if options.capture then
		available.capture = true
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
			local payload = Arguments.pack(request.payload)
			local result = Arguments.pack(actor.run(function(): unknown
				local copied = table.clone(request)
				copied.payload = Arguments.unpack(payload, same)
				return Registries.dispatch(registry, available, copied)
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
