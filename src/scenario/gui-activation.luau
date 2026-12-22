--!strict

local Outcome = {}

function Outcome.activationRoute(selected: boolean, isButton: boolean): "keyboard" | "pointer" | "refuse"
	return if selected then "keyboard" else if isButton then "pointer" else "refuse"
end

function Outcome.awaitCompletion(
	verify: () -> boolean,
	now: () -> number,
	pause: (number) -> ...unknown,
	pollSeconds: number,
	timeoutSeconds: number
): boolean
	local deadline = now() + timeoutSeconds
	while true do
		if verify() then
			return true
		end
		if now() >= deadline then
			return false
		end
		pause(math.min(pollSeconds, deadline - now()))
	end
end

function Outcome.needsPointerFallback(isButton: boolean, activated: boolean, completed: boolean): boolean
	return isButton and not activated and not completed
end

function Outcome.beforeSelection(completed: boolean, attached: boolean): "complete" | "select" | "retired"
	return if completed then "complete" else if attached then "select" else "retired"
end

function Outcome.needsPointerRetry(completed: boolean, attached: boolean): boolean
	if completed then
		return false
	end
	assert(attached, "GUI retired before the expected outcome")
	return true
end

function Outcome.fallbackAfterSettle(settled: boolean, pending: boolean): "complete" | "click" | "unsettled"
	return if not pending then "complete" elseif settled then "click" else "unsettled"
end

return Outcome
