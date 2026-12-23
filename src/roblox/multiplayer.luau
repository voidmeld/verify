--!strict
local Shape = require "../core/shape"
local Core = require "../core"
local Native = require "./experience-host"

export type Connection = { Disconnect: (Connection) -> () }
export type Player = { UserId: number, Name: string, Parent: unknown }
export type Remote = {
	FireClient: (Remote, Player, unknown) -> (),
	FireServer: (Remote, unknown) -> (),
	OnServerEvent: { Connect: (unknown, (Player, unknown) -> ()) -> Connection },
	OnClientEvent: { Connect: (unknown, (unknown) -> ()) -> Connection },
}
export type ServerOptions = {
	remote: Remote,
	runId: string,
	clients: number,
	authorize: (Player) -> boolean,
	registry: Native.Registry,
	engine: Native.Engine,
	sleep: (number) -> (),
	deadlineSeconds: number,
	armed: (() -> ())?,
}
export type DeliveryReason = "request_missing" | "run_id_mismatch" | "remote_missing"
export type DeliveryChannel = { FireServer: (DeliveryChannel, string, string) -> () }
export type DeliveryStorage = { FindFirstChild: (DeliveryStorage, string) -> DeliveryChannel? }
export type ClientOptions = {
	remote: Remote,
	undeliverable: ((DeliveryReason, string) -> ())?,
	runId: string,
	registry: Native.Registry,
	capabilities: { string },
	now: () -> number,
	capture: ((string) -> { Core.Artifact })?,
	close: (() -> ())?,
	spawn: (() -> ()) -> (),
}

local DELIVERY_CHANNEL = "VerifyDelivery"

local function undeliverable(storage: DeliveryStorage, reason: DeliveryReason, detail: string): boolean
	local channel = storage:FindFirstChild(DELIVERY_CHANNEL)
	if channel == nil then
		return false
	end
	channel:FireServer(reason, detail)
	return true
end
local function record(value: unknown): { [string]: unknown }
	assert(type(value) == "table", "session message must be a record")
	return Shape.record(value, "session message")
end
local function strings(value: unknown): { string }
	assert(type(value) == "table", "expected capability list")
	local result: { string } = {}
	for _, item in value do
		assert(type(item) == "string" and item ~= "", "invalid capability")
		result[#result + 1] = item
	end
	return result
end

local function server(context: Core.Context, options: ServerOptions): Core.CaseHost
	assert(options.engine.context == "server", "multiplayer coordinator must run on the server")
	assert(
		options.runId ~= "" and options.clients >= 1 and options.clients <= 8 and options.clients % 1 == 0,
		"invalid session identity or client count"
	)
	local players: { [string]: Player }, assigned: { [Player]: string }, ready: { [string]: { string } } = {}, {}, {}
	local pending: { [string]: { actor: string, response: unknown } }, acks: { [string]: string } = {}, {}
	local sequence, joined, closed, closing, connection: Connection? = 0, 0, false, false, nil

	local function close()
		if closed or closing then
			return
		end
		closing = true
		local failures: { string } = {}
		for actor, player in players do
			if player.Parent ~= nil then
				local ok, reason =
					pcall(options.remote.FireClient, options.remote, player, { runId = options.runId, kind = "close" })
				if not ok then
					acks[actor] = tostring(reason)
				end
			end
		end
		local limit = options.engine.now() + math.min(3, context:remainingSeconds())
		while options.engine.now() < limit do
			local waiting = false
			for actor, player in players do
				waiting = waiting or (player.Parent ~= nil and acks[actor] == nil)
			end
			if not waiting then
				break
			end
			options.sleep(0.01)
		end
		for actor, player in players do
			if player.Parent ~= nil and acks[actor] ~= "" then
				failures[#failures + 1] = actor .. ": " .. (acks[actor] or "cleanup acknowledgment timed out")
			end
		end
		closed = true
		if connection then
			connection:Disconnect()
		end
		table.clear(pending)
		assert(#failures == 0, table.concat(failures, "; "))
	end
	context:defer(close)
	connection = options.remote.OnServerEvent:Connect(function(player: Player, value: unknown)
		if closed or not options.authorize(player) or type(value) ~= "table" then
			return
		end
		local fields = record(value)
		if fields.runId ~= options.runId then
			return
		end
		local actor = assigned[player]
		if fields.kind == "closed" and closing and actor ~= nil then
			acks[actor] = if fields.ok == true then "" else tostring(fields.error)
		elseif closing then
			return
		elseif fields.kind == "hello" then
			if actor == nil then
				if joined >= options.clients then
					return
				end
				joined += 1
				actor = "client-" .. tostring(joined)
				assigned[player], players[actor] = actor, player
			end
			options.remote:FireClient(player, { runId = options.runId, kind = "welcome", actor = actor })
		elseif fields.kind == "ready" and actor ~= nil then
			local ok, caps = pcall(strings, fields.capabilities)
			if ok then
				ready[actor] = caps
			end
		elseif fields.kind == "response" and type(fields.id) == "string" then
			local waiting = pending[fields.id]
			if waiting and waiting.actor == actor and waiting.response == nil then
				waiting.response = fields.response
			end
		end
	end)
	if options.armed then
		options.armed()
	end
	local deadline = options.engine.now() + math.min(options.deadlineSeconds, context:remainingSeconds())
	while true do
		local count = 0
		for actor in ready do
			assert(players[actor].Parent ~= nil, "actor disconnected during readiness: " .. actor)
			count += 1
		end
		if count == options.clients then
			break
		end
		assert(options.engine.now() < deadline, "multiplayer actor readiness timed out")
		options.sleep(0.02)
	end
	local actorContexts: { [string]: Native.Context } = { server = "server" }
	local capabilities = { if options.engine.simulated then "simulated-multiplayer" else "native-multiplayer" }
	for actor, caps in ready do
		actorContexts[actor] = "client"
		for _, cap in caps do
			capabilities[#capabilities + 1] = actor .. ":" .. cap
			if not table.find(capabilities, cap) then
				capabilities[#capabilities + 1] = cap
			end
		end
	end
	local function exchange(envelope: Native.Envelope): unknown
		assert(not closed, "multiplayer session is closed")
		local actor = envelope.request.actor
		local player = players[actor]
		assert(player ~= nil and ready[actor] ~= nil and player.Parent ~= nil, "actor unavailable: " .. actor)
		local limit = options.engine.now() + envelope.request.remainingSeconds
		local entry: { actor: string, response: unknown } = { actor = actor, response = nil }
		pending[envelope.id] = entry
		local ok, result = pcall(function(): unknown
			options.remote:FireClient(player, { runId = options.runId, kind = "request", envelope = envelope })
			while entry.response == nil do
				assert(player.Parent ~= nil, "actor disconnected: " .. actor)
				assert(options.engine.now() < limit, "actor response timed out: " .. actor)
				options.sleep(0.01)
			end
			return entry.response
		end)
		pending[envelope.id] = nil
		if not ok then
			error(result, 0)
		end
		return result
	end
	return Native.create {
		engine = options.engine,
		actor = "server",
		actors = actorContexts,
		registry = options.registry,
		capabilities = capabilities,
		sleep = options.sleep,
		transport = { exchange = exchange, close = close },
		capture = function(actor, checkpoint)
			assert(ready[actor] ~= nil and table.find(ready[actor], "capture") ~= nil, "capture unavailable: " .. actor)
			sequence += 1
			local id = "capture:" .. tostring(sequence)
			local response = record(exchange {
				id = id,
				request = {
					actor = actor,
					kind = "query",
					name = "verify.capture",
					payload = checkpoint,
					remainingSeconds = math.max(0.001, context:remainingSeconds()),
				},
			})
			assert(
				response.id == id
					and response.actor == actor
					and response.kind == "query"
					and response.name == "verify.capture",
				"capture response identity mismatch"
			)
			assert(response.ok == true, tostring(response.error))
			assert(type(response.value) == "table", "expected capture artifacts")
			local result: { Core.Artifact } = {}
			for _, item in response.value do
				local f = record(item)
				assert(type(f.name) == "string" and type(f.reference) == "string", "invalid capture")
				assert(f.mediaType == nil or type(f.mediaType) == "string", "invalid capture media type")
				result[#result + 1] = {
					name = f.name,
					reference = f.reference,
					mediaType = if type(f.mediaType) == "string" then f.mediaType else nil,
				}
			end
			return result
		end,
	}
end

local function client(options: ClientOptions): () -> ()
	assert(options.runId ~= "", "client requires a run identity")
	local actor: string?, closed, mismatched, connection: Connection? = nil, false, false, nil
	local capabilities = table.clone(options.capabilities)
	local registry: Native.Registry =
		{ actions = table.clone(options.registry.actions), queries = table.clone(options.registry.queries) }
	local capture = options.capture
	if capture then
		capabilities[#capabilities + 1] = "capture"
		registry.queries["verify.capture"] = Native.endpoint(function(value): string
			assert(type(value) == "string" and value ~= "", "capture requires checkpoint")
			return value
		end, function(name)
			return capture(name)
		end)
	end
	local function close()
		if closed then
			return
		end
		closed = true
		if connection then
			connection:Disconnect()
		end
		if options.close then
			options.close()
		end
	end
	connection = options.remote.OnClientEvent:Connect(function(value: unknown)
		if closed or type(value) ~= "table" then
			return
		end
		local fields = record(value)
		if fields.runId ~= options.runId then
			if options.undeliverable and not mismatched then
				mismatched = true
				options.undeliverable(
					"run_id_mismatch",
					"expected run " .. options.runId .. " but received " .. tostring(fields.runId)
				)
			end
			return
		end
		if fields.kind == "welcome" then
			assert(
				type(fields.actor) == "string" and (actor == nil or actor == fields.actor),
				"client actor identity changed"
			)
			actor = fields.actor
			options.remote:FireServer { runId = options.runId, kind = "ready", capabilities = capabilities }
		elseif fields.kind == "close" then
			local ok, reason = pcall(close)
			options.remote:FireServer {
				runId = options.runId,
				kind = "closed",
				ok = ok,
				error = if ok then nil else tostring(reason),
			}
		elseif fields.kind == "request" and actor ~= nil then
			local identity = actor
			options.spawn(function()
				local envelope = record(fields.envelope)
				local response = Native.respond(registry, capabilities, options.now, identity, envelope)
				if not closed then
					options.remote:FireServer {
						runId = options.runId,
						kind = "response",
						id = envelope.id,
						response = response,
					}
				end
			end)
		end
	end)
	options.remote:FireServer { runId = options.runId, kind = "hello" }
	return close
end

return { server = server, client = client, undeliverable = undeliverable, DELIVERY_CHANNEL = DELIVERY_CHANNEL }
