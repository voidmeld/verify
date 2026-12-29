--!strict

export type Clock = { now: () -> number, sleep: (seconds: number) -> (), cancelled: (() -> boolean)? }

return function(start: number?, onSleep: ((now: number) -> ())?): Clock
	local time = start or 0
	return {
		now = function(): number
			return time
		end,
		sleep = function(seconds: number)
			time += seconds
			if onSleep ~= nil then
				onSleep(time)
			end
		end,
	}
end
