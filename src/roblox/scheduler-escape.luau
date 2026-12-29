--!strict

type Call = () -> unknown
type Results = { [number]: unknown, n: number }

local WEAK_KEYS = table.freeze { __mode = "ks" }
local pack: (...unknown) -> Results = table.pack
local REQUEST = table.freeze {}

local function create(isCurrent: (thread) -> boolean)
	local carried: { [thread]: boolean } = setmetatable({}, WEAK_KEYS)
	local requests: { [thread]: Call } = setmetatable({}, WEAK_KEYS)

	local function outside(call: Call): unknown
		local thread = coroutine.running()
		if not carried[thread] and not isCurrent(thread) or not coroutine.isyieldable() then
			return call()
		end
		requests[thread] = call
		local ok, value = coroutine.yield(REQUEST)
		if not ok then
			error(value, 0)
		end
		return value
	end

	local function answer(thread: thread): (boolean, unknown)
		return pcall(outside, assert(requests[thread]))
	end

	local function carry(thread: thread, ...: unknown): ...unknown
		local before = carried[thread]
		carried[thread] = true
		local results = pack(coroutine.resume(thread, ...))
		while results[1] == true and results[2] == REQUEST do
			results = pack(coroutine.resume(thread, answer(thread)))
		end
		carried[thread] = before
		return table.unpack(results, 1, results.n)
	end

	local function wrap<A..., R...>(callback: (A...) -> R...): (...unknown) -> ...unknown
		local thread = coroutine.create(callback)
		return function(...: unknown): ...unknown
			local results = pack(carry(thread, ...))
			if results[1] ~= true then
				error(results[2], 2)
			end
			return table.unpack(results, 2, results.n)
		end
	end

	local coroutines: { [string]: unknown } = {
		close = coroutine.close,
		create = coroutine.create,
		isyieldable = coroutine.isyieldable,
		resume = carry,
		running = coroutine.running,
		status = coroutine.status,
		wrap = wrap,
		yield = coroutine.yield,
	}
	return { request = REQUEST, outside = outside, answer = answer, coroutines = table.freeze(coroutines) }
end

return create
