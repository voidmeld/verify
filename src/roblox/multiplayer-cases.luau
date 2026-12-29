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
	clients: { read [number]: Actor },
	registryOf: (actor: Actor) -> Registries.Registry?,
	resolve: (actor: string) -> Actor,
	capabilities: { string },
	capture: ((actor: string, checkpoint: string) -> { Core.Artifact })?,
	now: () -> number,
	sleep: (seconds: number) -> (),
	frameSeconds: number,
}

local WEAK_K = { __mode = "ks" }
local function same(object: Instance): Instance?
	return object
end
local function noop() end

local function host(options: Options): (Core.CaseHost, (client: Actor) -> ())
	local capabilities, available: { [string]: true } = table.clone(options.capabilities), {}
	for _, capability in capabilities do
		available[capability] = true
	end
	local registries: { [Actor]: Registries.Registry } = {}
	setmetatable(registries, WEAK_K)
	local function registryFor(actor: Actor): Registries.Registry
		local registry = registries[actor]
		if registry == nil then
			registry = options.registryOf(actor) or { actions = {}, queries = {} }
			registries[actor] = registry
		end
		return registry
	end
	local function addCap(cap: string)
		if not available[cap] then
			available[cap], capabilities[#capabilities + 1] = true, cap
		end
	end
	local function advertise(actor: Actor)
		for _, name in Registries.capabilities(registryFor(actor)) do
			addCap(name)
			addCap(actor.actor .. ":" .. name)
		end
	end
	advertise(options.server)
	for _, client in options.clients do
		advertise(client)
	end
	if options.capture then
		available.capture, capabilities[#capabilities + 1] = true, "capture"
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
			local registry, payload = registryFor(actor), Arguments.pack(request.payload)
			local result = Arguments.pack(actor.run(function(): unknown
				local copied = table.clone(request)
				copied.payload = Arguments.unpack(payload, same)
				return Registries.dispatch(registry, available, copied)
			end, math.max(request.deadline - options.now(), options.frameSeconds)))
			local value = Arguments.unpack(result, same)
			return value
		end,
		close = noop,
	}
	return made, function(client: Actor)
		advertise(client)
		table.sort(capabilities)
	end
end

return { host = host }
