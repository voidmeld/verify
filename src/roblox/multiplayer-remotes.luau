--!strict

local Arguments = require "./remote-arguments"
local Environment = require "./environment"
local EnvironmentTypes = require "./environment-types"
local Every = require "./every"
local Types = require "./place-types"
local Vm = require "./value"

type Instance = Environment.Instance
type Methods = { [string]: { [string]: unknown } }
type Sender = { read send: (run: () -> ()) -> () }
export type Side = {
	actor: string,
	engine: Types.Engine,
	tag: { source: string },
	refuse: (message: string) -> never,
}
export type Link = Side & {
	player: Instance,
	up: { reliable: Sender, unreliable: Sender },
	down: { reliable: Sender, unreliable: Sender },
	toServer: (Instance) -> Instance?,
	toClient: (Instance) -> Instance?,
	receivedByServer: (Instance) -> Instance?,
	receivedByClient: (Instance) -> Instance?,
	retired: (Instance) -> boolean,
}
export type Options = {
	server: Side,
	links: () -> { Link },
	visible: (remote: Instance, player: Instance) -> boolean,
}
export type Remotes = {
	serverMethods: () -> Methods,
	clientMethods: (link: Link) -> Methods,
	flush: (side: Side) -> (),
	disconnect: (link: Link) -> (),
	discarded: (side: Side) -> number,
}
type Backlog = { remote: Instance, event: string, queue: { () -> () }, dropped: number }
type Waiting = { remote: Instance, ready: () -> boolean, run: () -> () }
type Call = { link: Link, settle: (ok: boolean, packed: Arguments.Packed?, reason: string?) -> () }
type Inbox = { backlogs: { Backlog }, waiting: { Waiting }, missed: { [Instance]: number }, discarded: number }

local QUEUE_LIMIT = 256

local function create(options: Options): Remotes
	local server = options.server
	local inboxes: { [Side]: Inbox } = {}
	setmetatable(inboxes, { __mode = "ks" })
	local calls: { Call } = {}

	local function inboxOf(side: Side): Inbox
		local inbox = inboxes[side]
		if inbox == nil then
			inbox = { backlogs = {}, waiting = {}, missed = {}, discarded = 0 }
			setmetatable(inbox.missed, { __mode = "ks" })
			inboxes[side] = inbox
		end
		return inbox
	end

	local function guarded<T>(side: Side, body: () -> T): T
		local ok, result = pcall(body)
		if ok then
			return result
		end
		local message = tostring(result)
		if string.find(message, "^unsupported_") then
			side.refuse(message)
		end
		error(message, 0)
	end

	local function pack(side: Side, ...: unknown): Arguments.Packed
		local values = table.pack(...)
		return guarded(side, function(): Arguments.Packed
			return Arguments.pack(table.unpack(values, 1, values.n))
		end)
	end

	local function deliverable(side: Side, packed: Arguments.Packed): boolean
		local fits = false
		guarded(side, function(): nil
			fits = Arguments.deliverable(packed)
			return nil
		end)
		return fits
	end

	local function listening(side: Side, remote: Instance, event: string): boolean
		local environment = side.engine.environment
		return environment.isAlive(remote) and environment.connectionsOf(environment.event(remote, event)) > 0
	end

	local function dropped(side: Side, remote: Instance, event: string, reason: string, count: number)
		if bit32.band(count, count - 1) ~= 0 then
			return
		end
		side.engine.record(
			"error",
			("Remote event invocation %s for %s; did you forget to implement %s? (%d events dropped)"):format(
				reason,
				remote:GetFullName(),
				event,
				count
			),
			"network"
		)
	end

	local function receive(side: Side, remote: Instance, event: string, reliable: boolean, run: () -> ())
		local inbox = inboxOf(side)
		local existing: Backlog? = nil
		for _, candidate in inbox.backlogs do
			if candidate.remote == remote then
				existing = candidate
				break
			end
		end
		if existing == nil and listening(side, remote, event) then
			inbox.missed[remote] = nil
			run()
			return
		end
		if not reliable then
			inbox.discarded += 1
			local count: number = inbox.missed[remote] or 0
			inbox.missed[remote] = count + 1
			dropped(side, remote, event, "discarded event", count + 1)
			return
		end
		local backlog: Backlog = existing or { remote = remote, event = event, queue = {}, dropped = 0 }
		if existing == nil then
			table.insert(inbox.backlogs, backlog)
		end
		if #backlog.queue >= QUEUE_LIMIT then
			backlog.dropped += 1
			dropped(side, remote, event, "queue exhausted", backlog.dropped)
			return
		end
		table.insert(backlog.queue, run)
	end

	local function flush(side: Side)
		local inbox = inboxOf(side)
		local due: { () -> () } = {}
		local waiting = inbox.waiting
		inbox.waiting = {}
		for _, entry in waiting do
			if entry.ready() then
				table.insert(due, entry.run)
			else
				table.insert(inbox.waiting, entry)
			end
		end
		table.insert(due, function()
			Every.run(table.clone(inbox.backlogs), function(backlog: Backlog)
				while #backlog.queue > 0 and listening(side, backlog.remote, backlog.event) do
					local run = table.remove(backlog.queue, 1)
					assert(run)()
				end
			end)
		end)
		local ok, failure = pcall(function(): nil
			Every.run(due, function(run: () -> ())
				run()
			end)
			return nil
		end)
		local kept: { Backlog } = {}
		for _, backlog in inbox.backlogs do
			if #backlog.queue > 0 and side.engine.environment.isAlive(backlog.remote) then
				table.insert(kept, backlog)
			end
		end
		inbox.backlogs = kept
		if not ok then
			error(failure, 0)
		end
	end

	local function kindOf(remote: Instance): boolean
		return remote.ClassName ~= "UnreliableRemoteEvent"
	end

	local function onClient(link: Link, remote: Instance, reliable: boolean, run: (Instance) -> ())
		local function present(): boolean
			return link.toClient(remote) ~= nil or not server.engine.environment.isAlive(remote)
		end
		local function start()
			local copy = link.toClient(remote)
			if copy then
				run(copy)
			end
		end
		local inbox = inboxOf(link)
		local queued = false
		for _, entry in inbox.waiting do
			queued = queued or entry.remote == remote
		end
		if present() and not queued then
			start()
		elseif reliable then
			table.insert(inbox.waiting, { remote = remote, ready = present, run = start })
		else
			inbox.discarded += 1
		end
	end

	local function fireClient(link: Link, remote: Instance, packed: Arguments.Packed)
		local reliable = kindOf(remote)
		if not reliable and not deliverable(server, packed) then
			inboxOf(link).discarded += 1
			return
		end
		local lane = if reliable then link.down.reliable else link.down.unreliable
		lane.send(function()
			onClient(link, remote, reliable, function(copy)
				receive(link, copy, "OnClientEvent", reliable, function()
					link.engine.environment
						.event(copy, "OnClientEvent")
						:Fire(Arguments.unpack(packed, link.receivedByClient))
				end)
			end)
		end)
	end

	local function linkFor(player: unknown, method: string): Link?
		if not Environment.isInstance(player) or Environment.assertInstance(player).ClassName ~= "Player" then
			error(method .. ": player argument must be a Player object", 0)
		end
		for _, link in options.links() do
			if link.player == player then
				return link
			end
		end
		return nil
	end

	local function requireVisible(remote: Instance, link: Link)
		if not options.visible(remote, link.player) then
			server.refuse(
				("unsupported_remote: %s is not in a container that replicates to %s, so that client cannot receive it"):format(
					remote:GetFullName(),
					link.actor
				)
			)
		end
	end

	local function invoke(
		side: Side,
		link: Link,
		lanes: { send: Sender, reply: Sender },
		start: (settle: (boolean, Arguments.Packed?, string?) -> ()) -> (),
		resolve: Arguments.Resolve
	): ...unknown
		if not coroutine.isyieldable() then
			error("a RemoteFunction invocation must run in a scheduled thread", 0)
		end
		local scheduler = side.engine.environment.scheduler
		local answer: Arguments.Packed? = nil
		local failure: string? = nil
		scheduler.block(function(thread: thread)
			local call: Call
			local settled = false
			call = {
				link = link,
				settle = function(ok: boolean, packed: Arguments.Packed?, reason: string?)
					if settled then
						return
					end
					settled = true
					local index = table.find(calls, call)
					if index then
						table.remove(calls, index)
					end
					if ok then
						answer = packed
					else
						failure = reason or "the remote function failed"
					end
					scheduler.resume(thread)
				end,
			}
			table.insert(calls, call)
			lanes.send.send(function()
				start(function(ok: boolean, packed: Arguments.Packed?, reason: string?)
					lanes.reply.send(function()
						call.settle(ok, packed, reason)
					end)
				end)
			end)
		end)
		if failure ~= nil then
			error(failure, 0)
		end
		return Arguments.unpack(assert(answer), resolve)
	end

	local function serve(
		side: Side,
		remote: Instance,
		callbackName: string,
		run: (callback: (...unknown) -> ...Vm.Value) -> ...Vm.Value,
		settle: (boolean, Arguments.Packed?, string?) -> ()
	)
		local environment = side.engine.environment
		local function callback(): Vm.Value
			return Vm.value(environment.propertyOf(remote, callbackName))
		end
		local function start()
			local handler = callback()
			if type(handler) ~= "function" then
				return
			end
			local context = environment.callbackContext(remote, callbackName)
			local release = environment.scheduler.own(context, function()
				settle(false, nil, EnvironmentTypes.CALLBACK_GONE)
			end)
			environment.scheduler.spawnTagged(context or side.tag, function()
				local ok, result = pcall(function(): Arguments.Packed
					return pack(side, run(handler))
				end)
				release()
				if ok then
					settle(true, result, nil)
				else
					settle(false, nil, tostring(result))
				end
			end)
		end
		if type(callback()) == "function" then
			start()
			return
		end
		table.insert(inboxOf(side).waiting, {
			remote = remote,
			ready = function(): boolean
				return type(callback()) == "function"
			end,
			run = start,
		})
	end

	local function serverOnly(method: string): () -> never
		return function(): never
			error(method .. " can only be called from the server", 0)
		end
	end
	local function clientOnly(method: string): () -> never
		return function(): never
			error(method .. " can only be called from the client", 0)
		end
	end

	local function serverMethods(): Methods
		local event: { [string]: unknown } = {
			FireServer = clientOnly "FireServer",
			FireClient = function(remote: Instance, player: unknown, ...: unknown)
				local link = linkFor(player, "FireClient")
				local packed = pack(server, ...)
				if link then
					requireVisible(remote, link)
					fireClient(link, remote, packed)
				end
			end,
			FireAllClients = function(remote: Instance, ...: unknown)
				local packed = pack(server, ...)
				for _, link in options.links() do
					requireVisible(remote, link)
					fireClient(link, remote, packed)
				end
			end,
		}
		return {
			RemoteEvent = event,
			UnreliableRemoteEvent = event,
			RemoteFunction = {
				InvokeServer = clientOnly "InvokeServer",
				InvokeClient = function(remote: Instance, player: unknown, ...: unknown): ...unknown
					local link = linkFor(player, "InvokeClient")
					if link == nil then
						error("InvokeClient: the player has left the server", 0)
					end
					local target = link
					requireVisible(remote, target)
					local packed = pack(server, ...)
					return invoke(
						server,
						target,
						{ send = target.down.reliable, reply = target.up.reliable },
						function(settle)
							onClient(target, remote, true, function(copy)
								serve(target, copy, "OnClientInvoke", function(callback)
									return callback(Arguments.unpack(packed, target.receivedByClient))
								end, settle)
							end)
						end,
						target.receivedByServer
					)
				end,
			},
		}
	end

	local function clientMethods(link: Link): Methods
		local function counterpart(remote: Instance): Instance?
			local target = link.toServer(remote)
			if target == nil and not link.retired(remote) then
				link.refuse(
					("unsupported_remote: %s exists only on %s, so the server cannot receive it"):format(
						remote:GetFullName(),
						link.actor
					)
				)
			end
			return target
		end
		local function alive(remote: Instance): boolean
			return server.engine.environment.isAlive(remote)
		end
		local event: { [string]: unknown } = {
			FireServer = function(remote: Instance, ...: unknown)
				local target = counterpart(remote)
				local packed = pack(link, ...)
				if target == nil then
					return
				end
				local reliable = kindOf(remote)
				if not reliable and not deliverable(link, packed) then
					inboxOf(server).discarded += 1
					return
				end
				local lane = if reliable then link.up.reliable else link.up.unreliable
				lane.send(function()
					if not alive(target) then
						return
					end
					receive(server, target, "OnServerEvent", reliable, function()
						server.engine.environment
							.event(target, "OnServerEvent")
							:Fire(link.player, Arguments.unpack(packed, link.receivedByServer))
					end)
				end)
			end,
			FireClient = serverOnly "FireClient",
			FireAllClients = serverOnly "FireAllClients",
		}
		return {
			RemoteEvent = event,
			UnreliableRemoteEvent = event,
			RemoteFunction = {
				InvokeClient = serverOnly "InvokeClient",
				InvokeServer = function(remote: Instance, ...: unknown): ...unknown
					local target = counterpart(remote)
					if target == nil then
						error("InvokeServer: the RemoteFunction was removed", 0)
					end
					local packed = pack(link, ...)
					return invoke(link, link, { send = link.up.reliable, reply = link.down.reliable }, function(settle)
						serve(server, target, "OnServerInvoke", function(callback)
							return callback(link.player, Arguments.unpack(packed, link.receivedByServer))
						end, settle)
					end, link.receivedByClient)
				end,
			},
		}
	end

	return {
		serverMethods = serverMethods,
		clientMethods = clientMethods,
		flush = flush,
		disconnect = function(link: Link)
			for _, call in table.clone(calls) do
				if call.link == link then
					call.settle(false, nil, "the client disconnected during the remote function call")
				end
			end
			inboxes[link] = nil
		end,
		discarded = function(side: Side): number
			return inboxOf(side).discarded
		end,
		QUEUE_LIMIT = QUEUE_LIMIT,
	}
end

return { create = create, QUEUE_LIMIT = QUEUE_LIMIT }
