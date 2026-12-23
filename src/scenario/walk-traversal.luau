--!strict

local WalkArrival = require "./walk-arrival"

export type Sample<P, D> = { position: P, direction: D, distance: number, pulse: boolean?, overshot: boolean? }
export type Context<P, D> = {
	now: () -> number,
	wait: (number) -> ...unknown,
	sample: () -> Sample<P, D>?,
	position: () -> P?,
	advance: (P, P) -> (),
	steer: (D) -> (),
	retry: (D, number) -> boolean,
	release: () -> (),
	replanAfterRetry: boolean?,
	destinationReached: (() -> boolean)?,
	continuousSteering: boolean?,
}
export type Options = {
	read precisionRadius: number,
	read maxSeconds: number,
	read tickWait: number,
	read tolerance: number,
	read arrivalPersistsAfterRelease: boolean?,
}

local PRECISION_PRESS_SECONDS = 0.025
local RELEASE_SETTLE_SECONDS = 0.1

local function radius(v: number): number
	assert(v >= 0 and v < math.huge, "walk precision radius must be finite and nonnegative")
	return v
end

local function traced(message: unknown): unknown
	return if type(message) == "string" then debug.traceback(message, 2) else message
end

local function runLeg<P, D>(
	precisionRadius: number,
	ctx: Context<P, D>,
	maxSec: number,
	tickWait: number,
	tol: number,
	persist: boolean?,
	pulseFeedback: boolean?
): (number, string)
	local distance, stopReason = math.huge, "timeout"
	local previous: P?, tracker: WalkArrival.Tracker? = nil, nil
	local startedAt = ctx.now()
	local ok, failure = xpcall(function(): unknown
		local deadline = ctx.now() + maxSec
		while ctx.now() < deadline do
			local sample = ctx.sample()
			local pulse = ctx.continuousSteering ~= true
				and (
					pulseFeedback == true
					or (sample ~= nil and sample.pulse == true and sample.distance <= precisionRadius)
				)
			if sample ~= nil then
				local before = previous
				if before ~= nil then
					ctx.advance(before, sample.position)
				end
				previous, distance = sample.position, sample.distance
				if ctx.destinationReached ~= nil and ctx.destinationReached() then
					stopReason = "destination_reached"
					break
				end
				local current = tracker or WalkArrival.begin(distance)
				if WalkArrival.reached(distance, tol) then
					stopReason = "arrived"
					break
				elseif sample.overshot then
					stopReason = "overshot"
					break
				end
				local verdict = WalkArrival.advance(
					current,
					ctx.now() - startedAt,
					distance,
					if pulse then math.max(tol, WalkArrival.PATH_WAYPOINT_TOLERANCE_STUDS) else nil
				)
				tracker = verdict.state
				if verdict.kind == "fail" then
					stopReason = "stalled"
					break
				elseif verdict.kind == "retry" then
					if not ctx.retry(sample.direction, verdict.retryIndex) then
						stopReason = "stalled"
						break
					elseif ctx.replanAfterRetry then
						stopReason = "recovery_replan"
						break
					end
				else
					ctx.steer(sample.direction)
				end
			end
			ctx.wait(
				if pulse
					then math.min(tickWait, PRECISION_PRESS_SECONDS, math.max(0, deadline - ctx.now()))
					else tickWait
			)
			local responded = sample ~= nil and ctx.position() ~= sample.position
			if pulseFeedback and sample ~= nil and responded then
				stopReason = "settled_outside"
				break
			elseif pulse and responded then
				ctx.release()
				ctx.wait(RELEASE_SETTLE_SECONDS)
			end
		end
		return nil
	end, traced)
	local released, releaseFailure = pcall(function(): unknown
		ctx.release()
		return nil
	end)
	if not ok then
		error(
			if released then failure else tostring(failure) .. "\nwalk cleanup failed: " .. tostring(releaseFailure),
			0
		)
	elseif not released then
		error(releaseFailure, 0)
	end
	ctx.wait(RELEASE_SETTLE_SECONDS)
	local settled = ctx.position()
	if settled ~= nil and previous ~= nil then
		ctx.advance(previous, settled)
	end
	local settledSample = ctx.sample()
	if settledSample ~= nil and (stopReason ~= "arrived" or persist ~= true) then
		distance = settledSample.distance
		if pulseFeedback and stopReason == "settled_outside" and WalkArrival.reached(distance, tol) then
			stopReason = "arrived"
		elseif stopReason == "arrived" and not WalkArrival.reached(distance, tol) then
			stopReason = "settled_outside"
		end
	end
	return distance, stopReason
end

local function run<P, D>(ctx: Context<P, D>, options: Options): (number, string)
	local precision = radius(options.precisionRadius)
	local deadline = ctx.now() + options.maxSeconds
	local distance, reason = runLeg(
		precision,
		ctx,
		options.maxSeconds,
		options.tickWait,
		options.tolerance,
		options.arrivalPersistsAfterRelease
	)
	local correctionDeadline = math.min(deadline, ctx.now() + 2)
	while reason == "settled_outside" and ctx.now() < correctionDeadline do
		local startedAt = ctx.now()
		distance, reason = runLeg(
			precision,
			ctx,
			correctionDeadline - startedAt,
			math.min(options.tickWait, PRECISION_PRESS_SECONDS),
			options.tolerance,
			options.arrivalPersistsAfterRelease,
			true
		)
		if ctx.now() <= startedAt then
			break
		end
	end
	return distance, reason
end

local function travelSeconds(studs: number, speed: number, precisionRadius: number): number
	local precision = radius(precisionRadius)
	assert(studs >= 0 and studs < math.huge, "walk travel distance must be finite and nonnegative")
	assert(speed > 0 and speed < math.huge, "walk travel speed must be finite and positive")
	local p = math.min(studs, precision)
	return (studs - p) / speed
		+ p / speed * (1 + RELEASE_SETTLE_SECONDS / PRECISION_PRESS_SECONDS)
		+ RELEASE_SETTLE_SECONDS
end

return table.freeze { run = run, travelSeconds = travelSeconds }
