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

local WEAK, heldWait: unknown = { __mode = "ks" }, nil
local waitSlot: { <A...>(Signal<A...>) -> A... } = setmetatable({}, {
	__index = function(): unknown
		return heldWait
	end,
})
local function first(...: unknown): unknown
	local v = ...
	return v
end

local function create(sched: Scheduler.Scheduler, errors: { string }, raising: boolean, collected: (string) -> ())
	local conns, running: { [thread]: boolean }, meters: { [unknown]: Meter } =
		0, setmetatable({}, WEAK), setmetatable({}, WEAK)
	local function finish<R...>(th: thread, start: number, ok: boolean, ...: R...): R...
		running[th] = nil
		if not ok then
			error(first(...), 0)
		elseif #errors > start then
			local parts: { string } = {}
			for i = start + 1, #errors do
				parts[#parts + 1], errors[i] = errors[i], nil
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
			local th = coroutine.running()
			if running[th] then
				return body(...)
			end
			running[th] = true
			return finish(th, #errors, pcall(body, ...))
		end
	end
	local function newSignal<A...>(initFires: number?): Signal<A...>
		type Rec = { run: (A...) -> (), connected: boolean, early: boolean, connection: Connection, context: unknown }
		local live: { Rec }, leading, fired = {}, 0, initFires or 0
		local function attach(handler: (A...) -> (), early: boolean?): Connection
			local conn: Connection
			local rec: Rec
			local forget: () -> ()
			conn = {
				Connected = true,
				Disconnect = function(_: Connection)
					if not rec.connected then
						return
					end
					rec.connected, conn.Connected, conns = false, false, conns - 1
					forget()
					local i = table.find(live, rec)
					if i then
						table.remove(live, i)
						leading -= if rec.early then 1 else 0
					end
				end,
			}
			Names.register(conn, "RBXScriptConnection")
			rec = {
				run = function(...: A...)
					local ok, err: unknown = pcall(handler, ...)
					if not ok then
						local msg = tostring(err)
						errors[#errors + 1] = msg
						if not raising then
							collected(msg)
						end
					end
				end,
				connected = true,
				early = early == true,
				connection = conn,
				context = sched.context(),
			}
			forget = sched.own(rec.context, function()
				conn:Disconnect()
			end)
			live[#live + 1], leading, conns = rec, leading + (if rec.early then 1 else 0), conns + 1
			return conn
		end
		local function wait(_: Signal<A...>): ...unknown
			return sched.block(function(waiter: thread)
				local conn: Connection?
				local function cleanup()
					if conn then
						conn:Disconnect()
						conn = nil
					end
				end
				conn = attach(function(...: unknown)
					cleanup()
					if coroutine.status(waiter) ~= "dead" then
						sched.spawn(waiter, ...)
					end
				end)
				return cleanup
			end)
		end
		local function run(r: Rec, ...: A...)
			if not r.connected then
				return
			elseif r.context ~= nil then
				sched.spawnTagged(r.context, r.run, ...)
			else
				sched.spawn(r.run, ...)
			end
		end
		local function dispatch(_: Signal<A...>, ...: A...)
			fired += 1
			if #live == 0 or sched.halted() then
				return
			elseif #live == 1 then
				run(live[1], ...)
				return
			end
			local cur, mixed = table.clone(live), leading > 0
			if mixed then
				for _, r in cur do
					if r.early then
						run(r, ...)
					end
				end
			end
			for i = #cur, 1, -1 do
				if not mixed or not cur[i].early then
					run(cur[i], ...)
				end
			end
		end
		heldWait = wait
		local typedWait = waitSlot[1]
		heldWait = nil
		local signal: Signal<A...> = {
			Connect = function(_: Signal<A...>, h: (A...) -> ()): Connection
				return attach(h)
			end,
			Wait = typedWait,
			Once = function(_: Signal<A...>, h: (A...) -> ()): Connection
				local c: Connection
				c = attach(function(...: A...)
					c:Disconnect()
					h(...)
				end)
				return c
			end,
			Fire = operation(dispatch),
			DisconnectAll = function(_: Signal<A...>)
				for _, r in table.clone(live) do
					r.connection:Disconnect()
				end
				table.clear(live)
			end,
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
	local function meterOf(v: unknown): Meter
		return assert(meters[v], "expected a signal from this environment")
	end
	return {
		connect = function(v: unknown, h: (...unknown) -> ()): Connection
			return meterOf(v).connect(h)
		end,
		connectFirst = function(v: unknown, h: (...unknown) -> ()): Connection
			return meterOf(v).connect(h, true)
		end,
		newSignal = newSignal,
		operation = operation,
		meters = meters,
		liveConnections = function()
			return conns
		end,
	}
end

return create
