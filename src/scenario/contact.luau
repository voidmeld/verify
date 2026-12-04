--!strict

export type Subscribe = (() -> ()) -> () -> ()

local function observe<T>(onBegin: Subscribe, onEnd: Subscribe, act: () -> T): (T, number, number)
	local begins, ends = 0, 0
	local stopBegin = onBegin(function()
		begins += 1
	end)
	local stopEnd: (() -> ())? = nil
	local ok, result = pcall(function(): T
		stopEnd = onEnd(function()
			ends += 1
		end)
		return act()
	end)
	local cleanBegin, beginError = pcall(stopBegin)
	local cleanEnd, endError = pcall(function()
		if stopEnd then
			stopEnd()
		end
	end)
	if not ok then
		error(result, 0)
	end
	if not cleanBegin then
		error(beginError, 0)
	end
	if not cleanEnd then
		error(endError, 0)
	end
	return result, begins, ends
end

return { observe = observe }
