--!strict

local function press(setDown: (boolean) -> (), pause: (number) -> ...unknown, seconds: number)
	assert(seconds >= 0 and seconds < math.huge, "input duration must be finite and nonnegative")
	local ok, failure = pcall(function()
		setDown(true)
		pause(seconds)
	end)
	local released, releaseFailure = pcall(setDown, false)
	if not ok then
		error(tostring(failure) .. (if released then "" else "\nrelease failed: " .. tostring(releaseFailure)), 0)
	end
	if not released then
		error(releaseFailure, 0)
	end
end

return { press = press }
