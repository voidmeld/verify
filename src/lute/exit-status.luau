--!strict

export type Ended = { read ok: boolean, read exitcode: number, read signal: string?, read timedOut: boolean? }

local TIMED_OUT = 124

local function code(ended: Ended): number
	local signal = ended.signal
	return if ended.timedOut == true
		then TIMED_OUT
		elseif signal ~= nil and signal ~= "" then 128 + (tonumber(signal) or 0)
		elseif ended.exitcode == 0 and not ended.ok then 1
		else ended.exitcode
end

local function killed(exitcode: number): boolean
	return exitcode >= 128 and exitcode <= 192
end

return { TIMED_OUT = TIMED_OUT, code = code, killed = killed }
