--!strict

export type Ended = {
	read ok: boolean,
	read exitcode: number,
	read signal: string?,
	read timedOut: boolean?,
}

local TIMED_OUT = 124
local SIGNALED = 128
local LAST_SIGNAL = 64

local function code(ended: Ended): number
	local signal = ended.signal
	if ended.timedOut == true then
		return TIMED_OUT
	elseif signal ~= nil and signal ~= "" then
		return SIGNALED + (tonumber(signal) or 0)
	elseif ended.exitcode == 0 and not ended.ok then
		return 1
	end
	return ended.exitcode
end

local function killed(exitcode: number): boolean
	return exitcode >= SIGNALED and exitcode <= SIGNALED + LAST_SIGNAL
end

return { TIMED_OUT = TIMED_OUT, code = code, killed = killed }
