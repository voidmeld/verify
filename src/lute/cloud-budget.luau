--!strict

local RATES: { [string]: number } = { input = 5, submit = 5, poll = 200, logs = 45 }

local function budget(now: () -> number, sleep: (number) -> ())
	local windows: { [string]: { number } } = {}
	return function(purpose: string, deadline: number?): boolean
		local rate = RATES[purpose]
		if not rate then
			return true
		end
		local window = windows[purpose] or {}
		windows[purpose] = window
		while true do
			local current = now()
			if deadline and current >= deadline then
				return false
			end
			while window[1] and window[1] + 60 <= current do
				table.remove(window, 1)
			end
			if #window < rate then
				table.insert(window, current)
				return true
			end
			local nextTime = window[1] + 60
			sleep((if deadline then math.min(deadline, nextTime) else nextTime) - current)
		end
	end
end

return budget
