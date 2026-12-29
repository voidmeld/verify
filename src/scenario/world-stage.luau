--!strict

local Shape = require "../core/shape"
local Wait = require "../core/wait"

export type Verb<P> = (player: P, subject: unknown, detail: unknown) -> unknown
export type Condition = { read name: string, read ready: () -> boolean, read timeoutSeconds: number? }
export type ReadyOptions = {
	read clock: Wait.Ops,
	read conditions: { Condition },
	read timeoutSeconds: number,
	read pollSeconds: number?,
}
export type Ready = { ok: boolean, reached: { string }, missing: string?, detail: string?, seconds: number }
export type Threads<T> = {
	read now: () -> number,
	read sleep: (seconds: number) -> ...unknown,
	read spawn: (body: () -> ()) -> T,
	read cancel: (running: T) -> (),
	read trace: ((running: T) -> string)?,
}
export type Guarded = { ok: boolean, reason: "finished" | "failed" | "stalled", detail: string?, seconds: number }
export type Owner = { own: (release: () -> ()) -> (), close: () -> { string } }

local function serve<P>(
	verbs: { [string]: Verb<P> }
): (player: P, verb: unknown, subject: unknown, detail: unknown) -> unknown
	local known = table.clone(verbs)
	return function(player: P, verb: unknown, subject: unknown, detail: unknown): unknown
		local handler = if type(verb) == "string" then known[verb] else nil
		if handler == nil then
			error("the stage has no verb " .. tostring(verb), 0)
		end
		return handler(player, subject, detail)
	end
end

local function ready(options: ReadyOptions): Ready
	assert(#options.conditions > 0, "a stage needs at least one readiness condition")
	local clock, poll = options.clock, options.pollSeconds or 0.05
	Shape.nonnegativeNumber(options.timeoutSeconds, "stage timeoutSeconds")
	local began = clock.now()
	local result: Ready = { ok = true, reached = {}, missing = nil, detail = nil, seconds = 0 }
	for _, condition in options.conditions do
		local left = math.max(0, options.timeoutSeconds - (clock.now() - began))
		local waited = Wait.waitUntil({
			name = condition.name,
			deadlineSeconds = math.min(left, condition.timeoutSeconds or left),
			pollSeconds = poll,
			probe = function(): (boolean, unknown, string?)
				local seen = condition.ready() == true
				return seen, seen, nil
			end,
		}, clock)
		if not waited.ok then
			result.ok, result.missing, result.detail = false, condition.name, waited.detail
			break
		end
		table.insert(result.reached, condition.name)
	end
	result.seconds = clock.now() - began
	return result
end

local function guard<T>(threads: Threads<T>, seconds: number, body: () -> (), pollSeconds: number?): Guarded
	Shape.nonnegativeNumber(seconds, "stage guard seconds")
	local poll = pollSeconds or 0.1
	assert(poll > 0, "stage guard pollSeconds must be positive")
	local finished, failure: string? = false, nil
	local began = threads.now()
	local running = threads.spawn(function()
		local ok, thrown = pcall(body)
		if not ok then
			failure = tostring(thrown)
		end
		finished = true
	end)
	while not finished and threads.now() - began < seconds do
		threads.sleep(poll)
	end
	local spent = threads.now() - began
	if finished then
		return {
			ok = failure == nil,
			reason = if failure == nil then "finished" else "failed",
			detail = failure,
			seconds = spent,
		}
	end
	local detail = ("stalled for %g seconds"):format(seconds)
	if threads.trace ~= nil then
		detail ..= " at\n" .. threads.trace(running)
	end
	local stopped, problem = pcall(threads.cancel, running)
	if not stopped then
		detail ..= "\nand could not be stopped: " .. tostring(problem)
	end
	return { ok = false, reason = "stalled", detail = detail, seconds = spent }
end

local function owner(): Owner
	local releases: { () -> () }, closed = {}, false
	return {
		own = function(release: () -> ())
			assert(not closed, "the stage is already closed")
			releases[#releases + 1] = release
		end,
		close = function(): { string }
			closed = true
			local problems: { string } = {}
			while #releases > 0 do
				local release = assert(table.remove(releases))
				local ok, thrown = pcall(release)
				if not ok then
					problems[#problems + 1] = tostring(thrown)
				end
			end
			return problems
		end,
	}
end

local function harness(begin: (runId: string, scenarioId: string, scope: Owner) -> ())
	local active: string?, scope: Owner?, busy = nil, nil, false
	local function start(runId: string, scenarioId: string): string
		assert(not busy and active == nil, "scenario still active")
		assert(runId ~= "" and scenarioId ~= "", "missing scenario identity")
		local fresh = owner()
		active, scope, busy = runId, fresh, true
		local ok, problem = pcall(begin, runId, scenarioId, fresh)
		busy = false
		if not ok then
			error(problem, 0)
		end
		return "started|" .. runId
	end
	local function reset(runId: string): string
		assert(not busy and active == runId, "scenario reset mismatch")
		busy = true
		local problems = assert(scope).close()
		assert(#problems == 0, table.concat(problems, "\n"))
		active, scope, busy = nil, nil, false
		return "reset|" .. runId
	end
	return table.freeze { start = start, reset = reset }
end

return table.freeze { serve = serve, ready = ready, guard = guard, owner = owner, harness = harness }
