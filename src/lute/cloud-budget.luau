--!strict

local RATES: { [string]: number } = { input = 5, submit = 5, poll = 200, logs = 45 }

return function(now: () -> number, sleep: (number) -> ())
	local windows: { [string]: { head: number, times: { number } } } = {}
	return function(purpose: string, deadline: number?): boolean
		local rate = RATES[purpose]
		if not rate then
			return true
		end
		local w = windows[purpose]
		if not w then
			w = { head = 1, times = {} }
			windows[purpose] = w
		end
		local times = w.times
		while true do
			local current = now()
			if deadline and current >= deadline then
				return false
			end
			while w.head <= #times and times[w.head] + 60 <= current do
				w.head += 1
			end
			if #times - w.head + 1 < rate then
				times[#times + 1] = current
				return true
			end
			local nextTime = times[w.head] + 60
			sleep((if deadline then math.min(deadline, nextTime) else nextTime) - current)
		end
	end
end
