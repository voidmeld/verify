--!strict

export type Callback<A... = ...unknown, R... = ...unknown> = (A...) -> R...
export type Task<A... = ...unknown, R... = ...unknown> = Callback<A..., R...> | thread

type Arguments = { [number]: unknown, n: number }
type Timer = { at: number, thread: thread, owner: thread? }
type Ready = { thread: thread, arguments: Arguments, depth: number }
local pack: (...unknown) -> Arguments = table.pack

local MAX_DEFER_DEPTH = 80
local MAX_WAITING = 100_000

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
}
export type Group = {
	clock: () -> number,
	advance: (seconds: number) -> (),
	drain: (budget: number) -> (),
	pending: () -> number,
	member: () -> Scheduler,
	close: (member: Scheduler) -> (),
}
type Owner = { failures: { string }, notify: (string) -> (), closed: boolean }

local WEAK_KEYS = table.freeze { __mode = "ks" }

local function unowned() end

local function createGroup(): Group
	local now = 0
	local ready: { Ready } = {}
	local running = 0
	local timers: { Timer } = {}
	local tags: { [thread]: unknown } = {}
	local cleanups: { [thread]: () -> () } = {}
	local owners: { [thread]: Owner } = {}
	local scopes: { [unknown]: { [{}]: () -> () } } = {}
	local retired: { [unknown]: boolean } = {}
	setmetatable(tags, WEAK_KEYS)
	setmetatable(owners, WEAK_KEYS)
	setmetatable(scopes, WEAK_KEYS)
	setmetatable(retired, WEAK_KEYS)
	local active: unknown = nil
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
			local ok, failure = pcall(function(): unknown
				cleanup()
				return nil
			end)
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

	local function run(thread: thread, ...: unknown): (boolean, unknown)
		if discarded(thread) then
			return true, nil
		end
		release(thread)
		local previous = active
		active = tags[thread]
		local ok, message = coroutine.resume(thread, ...)
		active = previous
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
		table.clear(timers)
	end

	local function admit()
		if #ready + #timers >= MAX_WAITING then
			halt(("runaway_threads: more than %d threads wait in this place, so it stopped"):format(MAX_WAITING))
		end
		alive()
	end

	local function push(thread: thread, depth: number, ...: unknown)
		if stopped then
			return
		end
		ready[#ready + 1] = { thread = thread, arguments = pack(...), depth = depth }
	end

	local function step()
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

	local function advance(seconds: number)
		alive()
		now += seconds
		local due: { { at: number, thread: thread, order: number } } = {}
		local keep: { Timer } = {}
		for order, timer in timers do
			if timer.at <= now then
				due[#due + 1] = { at = timer.at, thread = timer.thread, order = order }
			else
				keep[#keep + 1] = timer
			end
		end
		timers = keep
		table.sort(
			due,
			function(
				left: { at: number, thread: thread, order: number },
				right: { at: number, thread: thread, order: number }
			): boolean
				if left.at ~= right.at then
					return left.at < right.at
				end
				return left.order < right.order
			end
		)
		for _, entry in due do
			push(entry.thread, 0)
		end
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
		return #ready + #timers
	end

	local members: { [Scheduler]: Owner } = {}
	setmetatable(members, WEAK_KEYS)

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
		local scheduler =
			{ clock = clock, advance = advance, drain = drain, pending = pending, halt = halt, failures = failures }

		function scheduler.halted(): string?
			return stopped
		end

		function scheduler.resume(thread: thread, ...: unknown)
			release(thread)
			push(thread, 0, ...)
		end

		function scheduler.spawn<A..., R...>(callback: Task<A..., R...>, ...: A...): thread
			local thread = if type(callback) == "thread" then callback else coroutine.create(callback)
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
			local thread = if type(callback) == "thread" then callback else coroutine.create(callback)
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
			local thread = if type(callback) == "thread" then callback else coroutine.create(callback)
			local arguments = pack(...)
			admit()
			adopt(thread)
			local waiter = coroutine.create(function()
				start(thread, table.unpack(arguments, 1, arguments.n))
			end)
			owners[waiter] = owner
			timers[#timers + 1] = { at = now + math.max(seconds, 0), thread = waiter, owner = thread }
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
			local thread = coroutine.running()
			admit()
			adopt(thread)
			timers[#timers + 1] = { at = now + math.max(seconds or 0, 0), thread = thread }
			coroutine.yield()
			return seconds or 0
		end

		function scheduler.block(register: (thread) -> ...unknown): ...unknown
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
			local keptReady: { Ready } = {}
			for _, entry in ready do
				if entry.thread ~= thread then
					table.insert(keptReady, entry)
				end
			end
			ready = keptReady
			local keptTimers: { Timer } = {}
			for _, timer in timers do
				if timer.thread ~= thread and timer.owner ~= thread then
					table.insert(keptTimers, timer)
				end
			end
			timers = keptTimers
			if coroutine.status(thread) == "suspended" then
				coroutine.close(thread)
			end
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
		advance = advance,
		drain = drain,
		pending = pending,
		member = createMember,
		close = function(member: Scheduler)
			assert(members[member], "scheduler belongs to another group").closed = true
		end,
	}
end

local function create(): Scheduler
	return createGroup().member()
end

return { create = create, group = createGroup }
