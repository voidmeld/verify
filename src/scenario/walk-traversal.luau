--!strict

local WalkArrival = require "./walk-arrival"

export type Sample<P, D> = {
	position: P,
	direction: D,
	distance: number,
	pulse: boolean?,
	overshot: boolean?,
}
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

local function configure(precisionRadius: number)
	local PRECISION_PRESS_SECONDS = 0.025
	local RELEASE_SETTLE_SECONDS = 0.1

	local function travelSeconds(studs: number, speedStudsPerSecond: number): number
		assert(studs >= 0 and studs < math.huge, "walk travel distance must be finite and nonnegative")
		assert(
			speedStudsPerSecond > 0 and speedStudsPerSecond < math.huge,
			"walk travel speed must be finite and positive"
		)
		local precisionStuds = math.min(studs, precisionRadius)
		return (studs - precisionStuds) / speedStudsPerSecond
			+ precisionStuds / speedStudsPerSecond * (1 + RELEASE_SETTLE_SECONDS / PRECISION_PRESS_SECONDS)
			+ RELEASE_SETTLE_SECONDS
	end

	local function traced(message: unknown): unknown
		if type(message) == "string" then
			return debug.traceback(message, 2)
		end
		return message
	end

	local function runLeg<P, D>(
		context: Context<P, D>,
		maxSeconds: number,
		tickWait: number,
		tolerance: number,
		arrivalPersistsAfterRelease: boolean?,
		pulseFeedback: boolean?
	): (number, string)
		local distance = math.huge
		local stopReason = "timeout"
		local previous: P? = nil
		local tracker: WalkArrival.Tracker? = nil
		local startedAt = context.now()
		local ok, failure = xpcall(function(): unknown
			local deadline = context.now() + maxSeconds
			while context.now() < deadline do
				local sample = context.sample()
				local pulse = context.continuousSteering ~= true
					and (
						pulseFeedback == true
						or (sample ~= nil and sample.pulse == true and sample.distance <= precisionRadius)
					)
				if sample ~= nil then
					local before = previous
					if before ~= nil then
						context.advance(before, sample.position)
					end
					previous = sample.position
					distance = sample.distance
					if context.destinationReached ~= nil and context.destinationReached() then
						stopReason = "destination_reached"
						break
					end
					local current = tracker or WalkArrival.begin(distance)
					if WalkArrival.reached(distance, tolerance) then
						stopReason = "arrived"
						break
					end
					if sample.overshot then
						stopReason = "overshot"
						break
					end
					local verdict = WalkArrival.advance(
						current,
						context.now() - startedAt,
						distance,
						if pulse then math.max(tolerance, WalkArrival.PATH_WAYPOINT_TOLERANCE_STUDS) else nil
					)
					tracker = verdict.state
					if verdict.kind == "fail" then
						stopReason = "stalled"
						break
					elseif verdict.kind == "retry" then
						if not context.retry(sample.direction, verdict.retryIndex) then
							stopReason = "stalled"
							break
						end
						if context.replanAfterRetry then
							stopReason = "recovery_replan"
							break
						end
					else
						context.steer(sample.direction)
					end
				end
				context.wait(
					if pulse
						then math.min(tickWait, PRECISION_PRESS_SECONDS, math.max(0, deadline - context.now()))
						else tickWait
				)
				local responded = sample ~= nil and context.position() ~= sample.position
				if pulseFeedback and sample ~= nil and responded then
					stopReason = "settled_outside"
					break
				elseif pulse and responded then
					context.release()
					context.wait(RELEASE_SETTLE_SECONDS)
				end
			end
			return nil
		end, traced)
		local released, releaseFailure = pcall(function(): unknown
			context.release()
			return nil
		end)
		if not ok then
			if not released then
				error(tostring(failure) .. "\nwalk cleanup failed: " .. tostring(releaseFailure), 0)
			end
			error(failure, 0)
		elseif not released then
			error(releaseFailure, 0)
		end
		context.wait(RELEASE_SETTLE_SECONDS)
		local settled = context.position()
		if settled ~= nil and previous ~= nil then
			context.advance(previous, settled)
		end
		local settledSample = context.sample()
		if settledSample ~= nil then
			if stopReason ~= "arrived" or arrivalPersistsAfterRelease ~= true then
				distance = settledSample.distance
				if pulseFeedback and stopReason == "settled_outside" and WalkArrival.reached(distance, tolerance) then
					stopReason = "arrived"
				end
				if stopReason == "arrived" and not WalkArrival.reached(distance, tolerance) then
					stopReason = "settled_outside"
				end
			end
		end
		return distance, stopReason
	end

	local function run<P, D>(
		context: Context<P, D>,
		maxSeconds: number,
		tickWait: number,
		tolerance: number,
		arrivalPersistsAfterRelease: boolean?
	): (number, string)
		local deadline = context.now() + maxSeconds
		local distance, reason = runLeg(context, maxSeconds, tickWait, tolerance, arrivalPersistsAfterRelease)
		local correctionDeadline = math.min(deadline, context.now() + 2)
		while reason == "settled_outside" and context.now() < correctionDeadline do
			local startedAt = context.now()
			distance, reason = runLeg(
				context,
				correctionDeadline - startedAt,
				math.min(tickWait, PRECISION_PRESS_SECONDS),
				tolerance,
				arrivalPersistsAfterRelease,
				true
			)
			if context.now() <= startedAt then
				break
			end
		end
		return distance, reason
	end

	return { run = run, travelSeconds = travelSeconds }
end

local function radius(value: number): number
	assert(value >= 0 and value < math.huge, "walk precision radius must be finite and nonnegative")
	return value
end

local function run<P, D>(context: Context<P, D>, options: Options): (number, string)
	return configure(radius(options.precisionRadius)).run(
		context,
		options.maxSeconds,
		options.tickWait,
		options.tolerance,
		options.arrivalPersistsAfterRelease
	)
end

local function travelSeconds(studs: number, speedStudsPerSecond: number, precisionRadius: number): number
	return configure(radius(precisionRadius)).travelSeconds(studs, speedStudsPerSecond)
end

return table.freeze { run = run, travelSeconds = travelSeconds }
