--!strict

local task = require "@std/task"
local Runtime = require "../src/lute/runtime"

type Sleeper = { at: number, order: number, thread: thread }

return function(): Runtime.Time
	local now, order, running = 0, 0, 0
	local sleepers: { Sleeper } = {}
	local failure: string? = nil
	local owner = coroutine.running()

	local function settle()
		while running > 0 do
			task.wait()
		end
		if failure ~= nil then
			error(failure, 0)
		end
	end

	local function due(limit: number): Sleeper?
		local first: number? = nil
		for index, sleeper in sleepers do
			local best = if first ~= nil then sleepers[first] else nil
			local sooner = best == nil or sleeper.at < best.at or (sleeper.at == best.at and sleeper.order < best.order)
			if sleeper.at <= limit and sooner then
				first = index
			end
		end
		return if first ~= nil then table.remove(sleepers, first) else nil
	end

	return {
		clock = function(): number
			return now
		end,
		spawn = function(body: () -> ())
			running += 1
			task.spawn(function()
				local ok, thrown: unknown = pcall(body)
				if not ok then
					failure = tostring(thrown)
				end
				running -= 1
			end)
		end,
		wait = function(seconds: number)
			local at = now + math.max(0, seconds)
			local thread = coroutine.running()
			if thread ~= owner then
				order += 1
				table.insert(sleepers, { at = at, order = order, thread = thread })
				running -= 1
				coroutine.yield()
				return
			end
			settle()
			local sleeper = due(at)
			while sleeper ~= nil do
				now = math.max(now, sleeper.at)
				running += 1
				task.spawn(sleeper.thread)
				settle()
				sleeper = due(at)
			end
			now = at
		end,
	}
end
