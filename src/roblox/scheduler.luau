--!strict

local createEscape = require "./scheduler-escape"

export type Callback<A... = ...unknown, R... = ...unknown> = (A...) -> R...
export type Task<A... = ...unknown, R... = ...unknown> = Callback<A..., R...> | thread

type Arguments = { [number]: unknown, n: number }
type Timer = { at: number, thread: thread, arguments: Arguments }
type Ready = { thread: thread, arguments: Arguments, depth: number }
local pack: (...unknown) -> Arguments = table.pack

local EMPTY_ARGS: Arguments = pack()
local MAX_DEFER_DEPTH = 80
local MAX_WAITING = 100_000
local ARRIVAL_ROUNDS = 100

export type Scheduler = {
	clock: () -> number,
	tag: (thread: thread, value: unknown) -> (),
	onFailure: (handler: (string) -> ()) -> (),
	context: () -> unknown,
	spawn: <A..., R...>(callback: Task<A..., R...>, A...) -> thread,
	spawnTagged: <A..., R...>(tag: unknown, callback: Callback<A..., R...>, A...) -> thread,
	defer: <A..., R...>(callback: Task<A..., R...>, A...) -> thread,
	delay: <A..., R...>(seconds: number, callback: Task<A..., R...>, A...) -> thread,
	wait: (seconds: number?) -> number,
	block: (register: (thread) -> ...unknown) -> ...unknown,
	drain: (budget: number) -> (),
	advance: (seconds: number) -> (),
	resume: (thread: thread, ...unknown) -> (),
	cancel: (thread: thread) -> (),
	failures: { string },
	pending: () -> number,
	halt: (message: string) -> (),
	halted: () -> string?,
	scope: (tag: {}) -> (),
	own: (tag: unknown, dispose: () -> ()) -> () -> (),
	retire: (tag: {}) -> (),
	elapse: (seconds: number) -> (),
	expire: () -> (),
	arrive: (callback: () -> ()) -> (),
	outside: <T>(call: () -> T) -> T,
	coroutines: { [string]: unknown },
	nested: () -> boolean,
}
export type Group = {
	clock: () -> number,
	elapse: (seconds: number) -> (),
	drain: (budget: number) -> (),
	pending: () -> number,
	member: () -> Scheduler,
	close: (member: Scheduler) -> (),
}
type Owner = { failures: { string }, notify: (string) -> (), closed: boolean }

local WEAK_KEYS = table.freeze { __mode = "ks" }

local function unowned() end

local function filtered<T>(entries: { T }, keep: (T) -> boolean): { T }
	local kept: { T } = {}
	for _, entry in entries do
		if keep(entry) then
			table.insert(kept, entry)
		end
	end
	return kept
end

local function threadOf<A..., R...>(callback: Task<A..., R...>): thread
	return if type(callback) == "thread" then callback else coroutine.create(callback)
end

local function createGroup(options: { strict: boolean }?): Group
	local strict = options ~= nil and options.strict
	local now = 0
	local ready: { Ready } = {}
	local arrivals: { thread } = {}
	local running = 0
	local timers: { Timer } = {}
	local tags: { [thread]: unknown } = setmetatable({}, WEAK_KEYS)
	local cleanups: { [thread]: () -> () } = {}
	local owners: { [thread]: Owner } = setmetatable({}, WEAK_KEYS)
	local scopes: { [unknown]: { [{}]: () -> () } } = setmetatable({}, WEAK_KEYS)
	local retired: { [unknown]: boolean } = setmetatable({}, WEAK_KEYS)
	local active: unknown = nil
	local current: thread? = nil
	local stopped: string? = nil
	local function alive()
		if stopped then
			error(stopped, 0)
		end
	end
	local primary: Owner? = nil
	local function record(owned: Owner?, message: string)
		local owner = assert(owned or primary, message)
		owner.failures[#owner.failures + 1] = message
		owner.notify(message)
	end

	local function release(thread: thread)
		local cleanup = cleanups[thread]
		if cleanup then
			cleanups[thread] = nil
			local ok, failure: unknown = pcall(cleanup)
			if not ok then
				record(owners[thread], tostring(failure))
			end
		end
	end

	local function discarded(thread: thread): boolean
		local tag, owner = tags[thread], owners[thread]
		if not (tag ~= nil and retired[tag]) and not (owner ~= nil and owner.closed) then
			return false
		end
		release(thread)
		tags[thread] = nil
		if coroutine.status(thread) == "suspended" then
			coroutine.close(thread)
		end
		return true
	end

	local function describe(thread: thread, message: unknown): string
		local ok, trace = pcall(function(): unknown
			return debug.traceback(thread)
		end)
		if ok and type(trace) == "string" then
			return tostring(message) .. "\n" .. trace
		end
		return tostring(message)
	end

	local function requirePlace()
		if strict and current == nil then
			error("outside_place: this call waits for the place, so make it inside run", 0)
		end
	end

	local escape = createEscape(function(thread: thread): boolean
		return thread == current
	end)
	local outside = escape.outside

	local function run(thread: thread, ...: unknown): (boolean, unknown)
		if discarded(thread) then
			return true, nil
		end
		release(thread)
		local previous, outer = active, current
		active, current = tags[thread], thread
		local ok, message = coroutine.resume(thread, ...)
		while ok and message == escape.request do
			active, current = previous, outer
			local done, value = escape.answer(thread)
			active, current = tags[thread], thread
			ok, message = coroutine.resume(thread, done, value)
		end
		active, current = previous, outer
		if coroutine.status(thread) == "dead" then
			tags[thread] = nil
		end
		return ok, message
	end

	local function start(thread: thread, ...: unknown)
		if stopped then
			return
		end
		local tag = tags[thread]
		local ok, message = run(thread, ...)
		if not ok then
			local previous = active
			active = tag
			record(owners[thread], describe(thread, message))
			active = previous
		end
	end

	local function halt(message: string)
		stopped = stopped or message
		table.clear(ready)
		table.clear(arrivals)
		table.clear(timers)
	end

	local function admit()
		if #ready + #arrivals + #timers >= MAX_WAITING then
			halt(("runaway_threads: more than %d threads wait in this place, so it stopped"):format(MAX_WAITING))
		end
		alive()
	end

	local function push(thread: thread, depth: number, ...: unknown)
		if stopped then
			return
		end
		ready[#ready + 1] = {
			thread = thread,
			arguments = if select("#", ...) == 0 then EMPTY_ARGS else pack(...),
			depth = depth,
		}
	end

	local function step()
		if #ready == 0 then
			return
		end
		local batch = ready
		ready = {}
		for _, entry in batch do
			if coroutine.status(entry.thread) == "dead" then
				continue
			end
			if stopped then
				break
			end
			local outer = running
			running = entry.depth
			start(entry.thread, table.unpack(entry.arguments, 1, entry.arguments.n))
			running = outer
		end
	end

	local function clock(): number
		return now
	end

	local function elapse(seconds: number)
		alive()
		now += seconds
		local arrived = arrivals
		arrivals = {}
		for _, thread in arrived do
			push(thread, 0)
		end
	end

	local function takeDue(owner: Owner?): { Timer }
		local due: { Timer } = {}
		local orders: { [Timer]: number } = {}
		local keep: { Timer } = {}
		for order, timer in timers do
			if timer.at <= now and (owner == nil or owners[timer.thread] == owner) then
				due[#due + 1] = timer
				orders[timer] = order
			else
				keep[#keep + 1] = timer
			end
		end
		timers = keep
		table.sort(due, function(left: Timer, right: Timer): boolean
			return if left.at ~= right.at then left.at < right.at else orders[left] < orders[right]
		end)
		return due
	end

	local function advance(seconds: number)
		elapse(seconds)
		for _, timer in takeDue(nil) do
			push(timer.thread, 0, table.unpack(timer.arguments, 1, timer.arguments.n))
		end
	end

	local function expire(owner: Owner)
		for _, timer in takeDue(owner) do
			if coroutine.status(timer.thread) ~= "dead" then
				start(timer.thread, table.unpack(timer.arguments, 1, timer.arguments.n))
			end
		end
		alive()
	end

	local function drain(budget: number)
		local rounds = 0
		while #ready > 0 and rounds < budget do
			step()
			rounds += 1
		end
		alive()
	end

	local function pending(): number
		return #ready + #arrivals + #timers
	end

	local members: { [Scheduler]: Owner } = setmetatable({}, WEAK_KEYS)

	local function createMember(): Scheduler
		local failures: { string } = {}
		local owner: Owner = { failures = failures, notify = unowned, closed = false }
		primary = primary or owner
		local function adopt(thread: thread)
			if tags[thread] == nil then
				tags[thread] = active
			end
			if owners[thread] == nil then
				owners[thread] = owner
			end
		end
		local scheduler = {
			clock = clock,
			elapse = elapse,
			advance = advance,
			drain = drain,
			pending = pending,
			halt = halt,
			failures = failures,
			coroutines = escape.coroutines,
		}

		function scheduler.expire()
			expire(owner)
		end

		function scheduler.arrive(callback: () -> ())
			local thread = coroutine.create(function()
				callback()
				drain(ARRIVAL_ROUNDS)
			end)
			admit()
			adopt(thread)
			table.insert(arrivals, thread)
		end

		function scheduler.halted(): string?
			return stopped
		end

		function scheduler.resume(thread: thread, ...: unknown)
			release(thread)
			push(thread, 0, ...)
		end

		function scheduler.spawn<A..., R...>(callback: Task<A..., R...>, ...: A...): thread
			local thread = threadOf(callback)
			alive()
			adopt(thread)
			start(thread, ...)
			return thread
		end

		function scheduler.spawnTagged<A..., R...>(tag: unknown, callback: Callback<A..., R...>, ...: A...): thread
			local thread = coroutine.create(callback)
			alive()
			tags[thread], owners[thread] = tag, owner
			start(thread, ...)
			return thread
		end

		function scheduler.defer<A..., R...>(callback: Task<A..., R...>, ...: A...): thread
			local thread = threadOf(callback)
			local depth = running + 1
			if depth > MAX_DEFER_DEPTH then
				error(("Maximum re-entrancy depth (%d) exceeded calling task.defer"):format(MAX_DEFER_DEPTH), 2)
			end
			admit()
			adopt(thread)
			push(thread, depth, ...)
			return thread
		end

		function scheduler.delay<A..., R...>(seconds: number, callback: Task<A..., R...>, ...: A...): thread
			local thread = threadOf(callback)
			local arguments = pack(...)
			admit()
			adopt(thread)
			timers[#timers + 1] = { at = now + math.max(seconds, 0), thread = thread, arguments = arguments }
			return thread
		end

		function scheduler.onFailure(handler: (string) -> ())
			owner.notify = handler
		end

		function scheduler.tag(thread: thread, value: unknown)
			tags[thread] = value
		end

		function scheduler.context(): unknown
			return active
		end

		function scheduler.wait(seconds: number?): number
			requirePlace()
			local thread = coroutine.running()
			admit()
			adopt(thread)
			local started = now
			timers[#timers + 1] = { at = started + math.max(seconds or 0, 0), thread = thread, arguments = pack() }
			coroutine.yield()
			return math.max(now - started, seconds or 0)
		end

		function scheduler.block(register: (thread) -> ...unknown): ...unknown
			requirePlace()
			local thread = coroutine.running()
			adopt(thread)
			local cleanup = register(thread)
			if type(cleanup) == "function" then
				cleanups[thread] = cleanup
			end
			return coroutine.yield()
		end

		function scheduler.cancel(thread: thread)
			release(thread)
			tags[thread] = nil
			local function kept(entry: { thread: thread }): boolean
				return entry.thread ~= thread
			end
			ready, timers = filtered(ready, kept), filtered(timers, kept)
			if coroutine.status(thread) == "suspended" then
				coroutine.close(thread)
			end
		end

		function scheduler.outside<T>(call: () -> T): T
			local answer: { T } = {}
			outside(function(): nil
				answer[1] = call()
				return nil
			end)
			return answer[1]
		end

		function scheduler.nested(): boolean
			return current ~= nil and coroutine.running() ~= current
		end

		function scheduler.scope(tag: {})
			assert(not retired[tag], "a retired scope cannot run again")
			scopes[tag] = scopes[tag] or {}
		end

		function scheduler.own(tag: unknown, dispose: () -> ()): () -> ()
			local owned = if tag ~= nil then scopes[tag] else nil
			if owned == nil then
				return unowned
			end
			local entry = {}
			owned[entry] = dispose
			return function()
				owned[entry] = nil
			end
		end

		function scheduler.retire(tag: {})
			local owned = assert(scopes[tag], "only a scope can be retired")
			scopes[tag] = nil
			retired[tag] = true
			for _, dispose in table.clone(owned) do
				dispose()
			end
			table.clear(owned)
		end

		members[scheduler] = owner
		return scheduler
	end

	return {
		clock = clock,
		elapse = elapse,
		drain = drain,
		pending = pending,
		member = createMember,
		close = function(member: Scheduler)
			local owner = assert(members[member], "scheduler belongs to another group")
			owner.closed = true
			timers = filtered(timers, function(timer): boolean
				return not discarded(timer.thread)
			end)
		end,
	}
end

local function create(): Scheduler
	return createGroup().member()
end

return { create = create, group = createGroup }
