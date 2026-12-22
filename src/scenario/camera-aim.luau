--!strict

local CameraAim = {}

CameraAim.PAN_STEP_UNITS = 25
CameraAim.STEP_WAIT_SEC = 0.03
CameraAim.CALIBRATION_UNITS = 1
CameraAim.MIN_CALIBRATION_DEGREES = 0.25
CameraAim.MAX_PASS_UNITS = 60
CameraAim.MAX_PASS_DEGREES = 80
CameraAim.MAX_PASSES = 12
CameraAim.DEAD_ZONE_DEGREES = 2
CameraAim.MIN_MOVED_DEGREES = 0.5
CameraAim.REST_POLL_SEC = 0.2
CameraAim.REST_DEGREES = 0.5
CameraAim.REST_MAX_SEC = 3

type ControlContext = {
	deadline: number?,
	clock: (() -> number)?,
	holds: () -> boolean,
	pan: (units: number) -> (),
	wait: (seconds: number) -> ...unknown,
	log: ((line: string) -> ())?,
}

export type Context = ControlContext & {
	yawDegrees: () -> number?,
	bearingDegrees: () -> number?,
}

export type PitchContext = ControlContext & {
	pitchDegrees: () -> number?,
	elevationDegrees: () -> number?,
}

export type PanContext = {
	deadline: number?,
	clock: (() -> number)?,
	panStep: (units: number) -> boolean,
	wait: (seconds: number) -> ...unknown,
}

local function expired(context: { deadline: number?, clock: (() -> number)? }): boolean
	return context.deadline ~= nil and (context.clock or os.clock)() >= context.deadline
end

local function waitWithin(
	context: { deadline: number?, clock: (() -> number)?, wait: (number) -> ...unknown },
	seconds: number
): boolean
	if expired(context) then
		return false
	end
	local remaining = if context.deadline ~= nil then context.deadline - (context.clock or os.clock)() else seconds
	context.wait(math.max(0, math.min(seconds, remaining)))
	return not expired(context)
end

function CameraAim.signedYawDelta(fromDegrees: number, toDegrees: number): number
	local delta = toDegrees - fromDegrees
	while delta > 180 do
		delta -= 360
	end
	while delta < -180 do
		delta += 360
	end
	return delta
end

CameraAim.RESTORE_TOLERANCE_DEGREES = 3

function CameraAim.measuredResponse(deltaDegrees: number?, pixels: number, fallbackPerPixel: number): number
	if deltaDegrees == nil then
		return fallbackPerPixel
	end
	local measured = deltaDegrees / pixels
	return if math.abs(measured) >= 0.05 then measured else fallbackPerPixel
end

function CameraAim.restoreDrag(deltaDegrees: number, degreesPerPixel: number, pass: number): number?
	if math.abs(deltaDegrees) <= 3 or pass > 6 then
		return nil
	end
	local response = if math.abs(degreesPerPixel) >= 0.05
		then degreesPerPixel
		elseif degreesPerPixel < 0 then -0.5
		else 0.5
	return math.clamp(deltaDegrees / response, -80, 80)
end

function CameraAim.yawDegreesOfLook(lookX: number, lookZ: number): number?
	if math.abs(lookX) < 1e-4 and math.abs(lookZ) < 1e-4 then
		return nil
	end
	return math.deg(math.atan2(lookX, -lookZ))
end

function CameraAim.bearingDegreesOfReach(reachX: number, reachZ: number, fallback: number?): number?
	if math.abs(reachX) < 1e-3 and math.abs(reachZ) < 1e-3 then
		return fallback
	end
	return math.deg(math.atan2(reachX, -reachZ))
end

function CameraAim.pitchDegreesOfLook(lookX: number, lookY: number, lookZ: number): number?
	if math.abs(lookX) < 1e-4 and math.abs(lookY) < 1e-4 and math.abs(lookZ) < 1e-4 then
		return nil
	end
	return math.deg(math.atan2(lookY, math.sqrt(lookX * lookX + lookZ * lookZ)))
end

function CameraAim.elevationDegreesOfReach(reachX: number, reachY: number, reachZ: number, fallback: number?): number?
	if math.abs(reachX) < 1e-3 and math.abs(reachY) < 1e-3 and math.abs(reachZ) < 1e-3 then
		return fallback
	end
	return CameraAim.pitchDegreesOfLook(reachX, reachY, reachZ)
end

function CameraAim.panInSteps(context: PanContext, units: number)
	local applied = 0
	while math.abs(applied) < math.abs(units) do
		if expired(context) then
			return
		end
		local step = math.clamp(units - applied, -CameraAim.PAN_STEP_UNITS, CameraAim.PAN_STEP_UNITS)
		applied += step
		if not context.panStep(step) then
			return
		end
		if not waitWithin(context, CameraAim.STEP_WAIT_SEC) then
			return
		end
	end
end

local function restDegrees(
	readDegrees: () -> number?,
	context: ControlContext,
	deltaDegrees: (number, number) -> number
): number?
	local last = readDegrees()
	local waited = 0
	while last ~= nil and waited < CameraAim.REST_MAX_SEC do
		if not waitWithin(context, CameraAim.REST_POLL_SEC) then
			return nil
		end
		waited += CameraAim.REST_POLL_SEC
		local now = readDegrees()
		if now == nil then
			return nil
		end
		if math.abs(deltaDegrees(last, now)) < CameraAim.REST_DEGREES then
			return now
		end
		last = now
	end
	return last
end

local function emit(context: ControlContext, line: string)
	if context.log ~= nil then
		context.log(line)
	end
end

local function aimDegrees(
	context: ControlContext,
	readDegrees: () -> number?,
	targetDegrees: () -> number?,
	deltaDegrees: (number, number) -> number,
	label: string
): boolean
	if expired(context) then
		return false
	end
	if context.holds() then
		return true
	end
	local before = readDegrees()
	local initialBearing = targetDegrees()
	if before == nil or initialBearing == nil then
		return false
	end
	local initialDelta = deltaDegrees(before, initialBearing)
	local calibrationUnits = if initialDelta < 0 then -CameraAim.CALIBRATION_UNITS else CameraAim.CALIBRATION_UNITS
	context.pan(calibrationUnits)
	if expired(context) then
		return false
	end
	local after = restDegrees(readDegrees, context, deltaDegrees)
	if after == nil then
		return not expired(context) and context.holds()
	end
	local moved = deltaDegrees(before, after)
	if math.abs(moved) < CameraAim.MIN_CALIBRATION_DEGREES then
		emit(context, ("[camera-aim] label=%s calibration moved %.2f degrees; pan inert"):format(label, moved))
		return context.holds()
	end
	local degreesPerUnit = moved / calibrationUnits
	for pass = 1, CameraAim.MAX_PASSES do
		if expired(context) then
			return false
		end
		if context.holds() then
			return true
		end
		local current = readDegrees()
		local desired = targetDegrees()
		if current == nil or desired == nil then
			return false
		end
		local delta = deltaDegrees(current, desired)
		if math.abs(delta) < CameraAim.DEAD_ZONE_DEGREES then
			return context.holds()
		end
		local maxUnits = math.min(CameraAim.MAX_PASS_UNITS, CameraAim.MAX_PASS_DEGREES / math.abs(degreesPerUnit))
		local units = math.clamp(delta / degreesPerUnit, -maxUnits, maxUnits)
		context.pan(units)
		if expired(context) then
			return false
		end
		local settled = restDegrees(readDegrees, context, deltaDegrees)
		if expired(context) then
			return false
		end
		local turned = if settled ~= nil then deltaDegrees(current, settled) else 0
		emit(
			context,
			("[camera-aim] label=%s pass=%d delta=%.1f units=%.3f perUnit=%.3f turned=%.1f holds=%s"):format(
				label,
				pass,
				delta,
				units,
				degreesPerUnit,
				turned,
				tostring(context.holds())
			)
		)
		if math.abs(turned) < CameraAim.MIN_MOVED_DEGREES then
			return context.holds()
		end
		degreesPerUnit = turned / units
	end
	return not expired(context) and context.holds()
end

function CameraAim.aimAtPoint(context: Context, label: string): boolean
	return aimDegrees(context, context.yawDegrees, context.bearingDegrees, CameraAim.signedYawDelta, label)
end

local function signedPitchDelta(fromDegrees: number, toDegrees: number): number
	return toDegrees - fromDegrees
end

function CameraAim.aimPitchAtPoint(context: PitchContext, label: string): boolean
	return aimDegrees(context, context.pitchDegrees, context.elevationDegrees, signedPitchDelta, label)
end

export type Recovery = {
	aim: () -> boolean,
	zoomOut: () -> (),
	settle: () -> (),
	abandoned: () -> boolean,
}

CameraAim.RECOVERY_ATTEMPTS = 3

function CameraAim.aimWithRecovery(recovery: Recovery, record: ((string) -> ())?): boolean
	for attempt = 1, CameraAim.RECOVERY_ATTEMPTS do
		if recovery.abandoned() or recovery.aim() then
			return true
		end
		if attempt < CameraAim.RECOVERY_ATTEMPTS then
			if record ~= nil then
				record(("camera_recovery:%d"):format(attempt))
			end
			recovery.zoomOut()
			recovery.settle()
		end
	end
	return false
end

return CameraAim
