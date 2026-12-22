--!strict

local Types = require "./environment-types"
local Scheduler = require "./scheduler"
local Names = require "./datatypes/names"
type Signal<A... = ...unknown> = Types.Signal<A...>
type Connection = Types.Connection

type Meter = {
	connections: () -> number,
	fires: () -> number,
	connect: ((...unknown) -> (), early: boolean?) -> Connection,
}

local heldWait: unknown
local waitSlot: { <A...>(Signal<A...>) -> A... } = setmetatable({}, {
	__index = function(): unknown
		return heldWait
	end,
})

local function create(
	scheduler: Scheduler.Scheduler,
	errors: { string },
	raising: boolean,
	collected: (message: string) -> ()
)
	local function first(...: unknown): unknown
		local values: { unknown } = { ... }
		return values[1]
	end
	local connections = 0
	local running: { [thread]: boolean } = {}
	setmetatable(running, { __mode = "ks" })
	local meters: { [unknown]: Meter } = {}
	setmetatable(meters, { __mode = "ks" })

	local function finish<R...>(thread: thread, start: number, ok: boolean, ...: R...): R...
		running[thread] = nil
		if not ok then
			error(first(...), 0)
		end
		if #errors > start then
			local parts: { string } = {}
			for index = start + 1, #errors do
				table.insert(parts, errors[index])
				errors[index] = nil
			end
			error(table.concat(parts, "\n"), 0)
		end
		return ...
	end

	local function operation<A..., R...>(body: (A...) -> R...): (A...) -> R...
		if not raising then
			return body
		end
		return function(...: A...): R...
			local thread = coroutine.running()
			if running[thread] then
				return body(...)
			end
			running[thread] = true
			return finish(thread, #errors, pcall(body, ...))
		end
	end

	local function newSignal<A...>(initialFires: number?): Signal<A...>
		type Record =
			{ run: (A...) -> (), connected: boolean, early: boolean, connection: Connection, context: unknown }
		local live: { Record } = {}
		local leading = 0
		local fired = initialFires or 0
		local signal: Signal<A...>
		local function attach(handler: (A...) -> (), early: boolean?): Connection
			local connection: Connection
			local record: Record
			local forget: () -> ()
			connection = {
				Connected = true,
				Disconnect = function(_self: Connection)
					if not record.connected then
						return
					end
					record.connected = false
					connection.Connected = false
					connections -= 1
					forget()
					local index = table.find(live, record)
					if index ~= nil then
						table.remove(live, index)
						if record.early then
							leading -= 1
						end
					end
				end,
			}
			Names.register(connection, "RBXScriptConnection")
			record = {
				run = function(...: A...)
					local ok, thrown: unknown = pcall(handler, ...)
					if not ok then
						table.insert(errors, tostring(thrown))
						if not raising then
							collected(tostring(thrown))
						end
					end
				end,
				connected = true,
				early = early == true,
				connection = connection,
				context = scheduler.context(),
			}
			forget = scheduler.own(record.context, function()
				connection:Disconnect()
			end)
			table.insert(live, record)
			if record.early then
				leading += 1
			end
			connections += 1
			return connection
		end
		local function wait(_self: Signal<A...>): ...unknown
			return scheduler.block(function(waiter: thread)
				local connection: Connection?
				local function cleanup()
					if connection then
						connection:Disconnect()
						connection = nil
					end
				end
				local function resume(...: unknown)
					cleanup()
					if coroutine.status(waiter) ~= "dead" then
						scheduler.spawn(waiter, ...)
					end
				end
				connection = attach(resume)
				return cleanup
			end)
		end
		local function run(record: Record, ...: A...)
			if not record.connected then
				return
			elseif record.context ~= nil then
				scheduler.spawnTagged(record.context, record.run, ...)
			else
				scheduler.spawn(record.run, ...)
			end
		end
		local function dispatch(_self: Signal<A...>, ...: A...)
			fired += 1
			if #live == 0 or scheduler.halted() then
				return
			end
			if #live == 1 then
				run(live[1], ...)
				return
			end
			local current = table.clone(live)
			local mixed = leading > 0
			if mixed then
				for _, record in current do
					if record.early then
						run(record, ...)
					end
				end
			end
			for index = #current, 1, -1 do
				local record = current[index]
				if not mixed or not record.early then
					run(record, ...)
				end
			end
		end
		local function disconnectAll(_self: Signal<A...>)
			for _, record in table.clone(live) do
				record.connection:Disconnect()
			end
			table.clear(live)
		end
		heldWait = wait
		local typedWait = waitSlot[1]
		heldWait = nil
		signal = {
			Connect = function(_self: Signal<A...>, handler: (A...) -> ()): Connection
				return attach(handler)
			end,
			Wait = typedWait,
			Once = function(_self: Signal<A...>, handler: (A...) -> ()): Connection
				local connection: Connection
				connection = attach(function(...: A...)
					connection:Disconnect()
					handler(...)
				end)
				return connection
			end,
			Fire = operation(dispatch),
			DisconnectAll = disconnectAll,
		}
		Names.register(signal, "RBXScriptSignal")
		meters[signal] = {
			connect = attach,
			connections = function(): number
				return #live
			end,
			fires = function(): number
				return fired
			end,
		}
		return signal
	end

	local function meterOf(value: unknown): Meter
		local meter = meters[value]
		assert(meter ~= nil, "expected a signal from this environment")
		return meter
	end

	return {
		connect = function(value: unknown, handler: (...unknown) -> ()): Connection
			return meterOf(value).connect(handler)
		end,
		connectFirst = function(value: unknown, handler: (...unknown) -> ()): Connection
			return meterOf(value).connect(handler, true)
		end,
		newSignal = newSignal,
		operation = operation,
		meters = meters,
		liveConnections = function()
			return connections
		end,
	}
end

return create
