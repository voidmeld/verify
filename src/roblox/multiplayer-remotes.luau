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
export type Side = { actor: string, engine: Types.Engine, tag: { source: string }, refuse: (message: string) -> never }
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
export type Options = { server: Side, links: () -> { Link }, visible: (remote: Instance, player: Instance) -> boolean }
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
local WEAK_K = { __mode = "ks" }

local function onlyOn(role: string, method: string): () -> never
	return function(): never
		error(method .. " can only be called from the " .. role, 0)
	end
end

local function create(options: Options): Remotes
	local server = options.server
	local inboxes: { [Side]: Inbox }, calls: { Call } = {}, {}
	setmetatable(inboxes, WEAK_K)

	local function inboxOf(side: Side): Inbox
		local inbox = inboxes[side]
		if inbox == nil then
			inbox = { backlogs = {}, waiting = {}, missed = {}, discarded = 0 }
			setmetatable(inbox.missed, WEAK_K)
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
		return guarded(side, function(): boolean
			return Arguments.deliverable(packed)
		end)
	end
	local function listening(side: Side, remote: Instance, event: string): boolean
		local env = side.engine.environment
		return env.isAlive(remote) and env.connectionsOf(env.event(remote, event)) > 0
	end
	local function dropped(side: Side, remote: Instance, event: string, reason: string, count: number)
		if bit32.band(count, count - 1) == 0 then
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
	end
	local function receive(side: Side, remote: Instance, event: string, reliable: boolean, run: () -> ())
		local inbox, existing: Backlog? = inboxOf(side), nil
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
			local count = (inbox.missed[remote] or 0) + 1
			inbox.discarded += 1
			inbox.missed[remote] = count
			dropped(side, remote, event, "discarded event", count)
			return
		end
		local backlog: Backlog = existing or { remote = remote, event = event, queue = {}, dropped = 0 }
		if existing == nil then
			inbox.backlogs[#inbox.backlogs + 1] = backlog
		end
		if #backlog.queue >= QUEUE_LIMIT then
			backlog.dropped += 1
			dropped(side, remote, event, "queue exhausted", backlog.dropped)
			return
		end
		backlog.queue[#backlog.queue + 1] = run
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
		local inbox, queued = inboxOf(link), false
		for _, entry in inbox.waiting do
			queued = queued or entry.remote == remote
		end
		if present() and not queued then
			start()
		elseif reliable then
			inbox.waiting[#inbox.waiting + 1] = { remote = remote, ready = present, run = start }
		else
			inbox.discarded += 1
		end
	end
	local function fireClient(link: Link, remote: Instance, packed: Arguments.Packed)
		local reliable = remote.ClassName ~= "UnreliableRemoteEvent"
		if not reliable and not deliverable(server, packed) then
			inboxOf(link).discarded += 1
			return
		end
		(if reliable then link.down.reliable else link.down.unreliable).send(function()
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
		sendLane: Sender,
		replyLane: Sender,
		start: (settle: (boolean, Arguments.Packed?, string?) -> ()) -> (),
		resolve: Arguments.Resolve
	): ...unknown
		if not coroutine.isyieldable() then
			error("a RemoteFunction invocation must run in a scheduled thread", 0)
		end
		local scheduler, answer: Arguments.Packed?, failure: string? = side.engine.environment.scheduler, nil, nil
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
			calls[#calls + 1] = call
			sendLane.send(function()
				start(function(ok: boolean, packed: Arguments.Packed?, reason: string?)
					replyLane.send(function()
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
		local env = side.engine.environment
		local function start()
			local handler = Vm.value(env.propertyOf(remote, callbackName))
			if type(handler) ~= "function" then
				return
			end
			local context = env.callbackContext(remote, callbackName)
			local release = env.scheduler.own(context, function()
				settle(false, nil, EnvironmentTypes.CALLBACK_GONE)
			end)
			env.scheduler.spawnTagged(context or side.tag, function()
				local ok, result = pcall(function(): Arguments.Packed
					return pack(side, run(handler))
				end)
				release()
				settle(ok, if ok then result else nil, if ok then nil else tostring(result))
			end)
		end
		if type(Vm.value(env.propertyOf(remote, callbackName))) == "function" then
			start()
			return
		end
		inboxOf(side).waiting[#inboxOf(side).waiting + 1] = {
			remote = remote,
			ready = function(): boolean
				return type(Vm.value(env.propertyOf(remote, callbackName))) == "function"
			end,
			run = start,
		}
	end

	return {
		serverMethods = function(): Methods
			local event: { [string]: unknown } = {
				FireServer = onlyOn("client", "FireServer"),
				FireClient = function(remote: Instance, player: unknown, ...: unknown)
					local link, packed = linkFor(player, "FireClient"), pack(server, ...)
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
					InvokeServer = onlyOn("client", "InvokeServer"),
					InvokeClient = function(remote: Instance, player: unknown, ...: unknown): ...unknown
						local link = linkFor(player, "InvokeClient")
						if link == nil then
							error("InvokeClient: the player has left the server", 0)
						end
						requireVisible(remote, link)
						local packed = pack(server, ...)
						return invoke(server, link, link.down.reliable, link.up.reliable, function(settle)
							onClient(link, remote, true, function(copy)
								serve(link, copy, "OnClientInvoke", function(callback)
									return callback(Arguments.unpack(packed, link.receivedByClient))
								end, settle)
							end)
						end, link.receivedByServer)
					end,
				},
			}
		end,
		clientMethods = function(link: Link): Methods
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
			local event: { [string]: unknown } = {
				FireServer = function(remote: Instance, ...: unknown)
					local target, packed = counterpart(remote), pack(link, ...)
					if target == nil then
						return
					end
					local reliable = remote.ClassName ~= "UnreliableRemoteEvent"
					if not reliable and not deliverable(link, packed) then
						inboxOf(server).discarded += 1
						return
					end
					(if reliable then link.up.reliable else link.up.unreliable).send(function()
						if not server.engine.environment.isAlive(target) then
							return
						end
						receive(server, target, "OnServerEvent", reliable, function()
							server.engine.environment
								.event(target, "OnServerEvent")
								:Fire(link.player, Arguments.unpack(packed, link.receivedByServer))
						end)
					end)
				end,
				FireClient = onlyOn("server", "FireClient"),
				FireAllClients = onlyOn("server", "FireAllClients"),
			}
			return {
				RemoteEvent = event,
				UnreliableRemoteEvent = event,
				RemoteFunction = {
					InvokeClient = onlyOn("server", "InvokeClient"),
					InvokeServer = function(remote: Instance, ...: unknown): ...unknown
						local target = counterpart(remote)
						if target == nil then
							error("InvokeServer: the RemoteFunction was removed", 0)
						end
						local packed = pack(link, ...)
						return invoke(link, link, link.up.reliable, link.down.reliable, function(settle)
							serve(server, target, "OnServerInvoke", function(callback)
								return callback(link.player, Arguments.unpack(packed, link.receivedByServer))
							end, settle)
						end, link.receivedByClient)
					end,
				},
			}
		end,
		flush = function(side: Side)
			local inbox, due: { () -> () } = inboxOf(side), {}
			local waiting = inbox.waiting
			inbox.waiting = {}
			for _, entry in waiting do
				if entry.ready() then
					due[#due + 1] = entry.run
				else
					inbox.waiting[#inbox.waiting + 1] = entry
				end
			end
			due[#due + 1] = function()
				Every.run(table.clone(inbox.backlogs), function(backlog: Backlog)
					while #backlog.queue > 0 and listening(side, backlog.remote, backlog.event) do
						assert(table.remove(backlog.queue, 1))()
					end
				end)
			end
			local ok, failure = pcall(function()
				Every.run(due, function(run: () -> ())
					run()
				end)
			end)
			local kept: { Backlog } = {}
			for _, backlog in inbox.backlogs do
				if #backlog.queue > 0 and side.engine.environment.isAlive(backlog.remote) then
					kept[#kept + 1] = backlog
				end
			end
			inbox.backlogs = kept
			if not ok then
				error(failure, 0)
			end
		end,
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
