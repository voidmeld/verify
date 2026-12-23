--!strict

local CameraAim = {
	PAN_STEP_UNITS = 25,
	STEP_WAIT_SEC = 0.03,
	CALIBRATION_UNITS = 1,
	MIN_CALIBRATION_DEGREES = 0.25,
	MAX_PASS_UNITS = 60,
	MAX_PASS_DEGREES = 80,
	MAX_PASSES = 12,
	DEAD_ZONE_DEGREES = 2,
	MIN_MOVED_DEGREES = 0.5,
	REST_POLL_SEC = 0.2,
	REST_DEGREES = 0.5,
	REST_MAX_SEC = 3,
	RESTORE_TOLERANCE_DEGREES = 3,
	RECOVERY_ATTEMPTS = 3,
}

type ControlContext = {
	deadline: number?,
	clock: (() -> number)?,
	holds: () -> boolean,
	pan: (units: number) -> (),
	wait: (seconds: number) -> ...unknown,
	log: ((line: string) -> ())?,
}
export type Context = ControlContext & { yawDegrees: () -> number?, bearingDegrees: () -> number? }
export type PitchContext = ControlContext & { pitchDegrees: () -> number?, elevationDegrees: () -> number? }
export type PanContext = {
	deadline: number?,
	clock: (() -> number)?,
	panStep: (units: number) -> boolean,
	wait: (seconds: number) -> ...unknown,
}
export type Recovery = { aim: () -> boolean, zoomOut: () -> (), settle: () -> (), abandoned: () -> boolean }

local function expired(ctx: { deadline: number?, clock: (() -> number)? }): boolean
	return ctx.deadline ~= nil and (ctx.clock or os.clock)() >= ctx.deadline
end

local function waitWithin(
	ctx: { deadline: number?, clock: (() -> number)?, wait: (number) -> ...unknown },
	sec: number
): boolean
	if expired(ctx) then
		return false
	end
	local rem = if ctx.deadline ~= nil then ctx.deadline - (ctx.clock or os.clock)() else sec
	ctx.wait(math.max(0, math.min(sec, rem)))
	return not expired(ctx)
end

function CameraAim.signedYawDelta(from: number, to: number): number
	local d = to - from
	return if d > 180 then (d + 180) % 360 - 180 elseif d < -180 then 180 - (180 - d) % 360 else d
end

function CameraAim.measuredResponse(delta: number?, px: number, fallback: number): number
	if delta == nil then
		return fallback
	end
	local m = delta / px
	return if math.abs(m) >= 0.05 then m else fallback
end

function CameraAim.restoreDrag(delta: number, perPx: number, pass: number): number?
	if math.abs(delta) <= 3 or pass > 6 then
		return nil
	end
	local r = if math.abs(perPx) >= 0.05 then perPx elseif perPx < 0 then -0.5 else 0.5
	return math.clamp(delta / r, -80, 80)
end

function CameraAim.yawDegreesOfLook(x: number, z: number): number?
	return if math.abs(x) < 1e-4 and math.abs(z) < 1e-4 then nil else math.deg(math.atan2(x, -z))
end

function CameraAim.bearingDegreesOfReach(x: number, z: number, fallback: number?): number?
	return if math.abs(x) < 1e-3 and math.abs(z) < 1e-3 then fallback else math.deg(math.atan2(x, -z))
end

function CameraAim.pitchDegreesOfLook(x: number, y: number, z: number): number?
	return if math.abs(x) < 1e-4
			and math.abs(y) < 1e-4
			and math.abs(z) < 1e-4
		then nil
		else math.deg(math.atan2(y, math.sqrt(x * x + z * z)))
end

function CameraAim.elevationDegreesOfReach(x: number, y: number, z: number, fallback: number?): number?
	return if math.abs(x) < 1e-3
			and math.abs(y) < 1e-3
			and math.abs(z) < 1e-3
		then fallback
		else CameraAim.pitchDegreesOfLook(x, y, z)
end

function CameraAim.panInSteps(ctx: PanContext, units: number)
	local applied = 0
	while math.abs(applied) < math.abs(units) and not expired(ctx) do
		local step = math.clamp(units - applied, -CameraAim.PAN_STEP_UNITS, CameraAim.PAN_STEP_UNITS)
		applied += step
		if not ctx.panStep(step) or not waitWithin(ctx, CameraAim.STEP_WAIT_SEC) then
			return
		end
	end
end

local function restDegrees(read: () -> number?, ctx: ControlContext, diff: (number, number) -> number): number?
	local last, waited = read(), 0
	while last ~= nil and waited < CameraAim.REST_MAX_SEC do
		if not waitWithin(ctx, CameraAim.REST_POLL_SEC) then
			return nil
		end
		waited += CameraAim.REST_POLL_SEC
		local now = read()
		if now == nil or math.abs(diff(last, now)) < CameraAim.REST_DEGREES then
			return now
		end
		last = now
	end
	return last
end

local function aimDegrees(
	ctx: ControlContext,
	read: () -> number?,
	target: () -> number?,
	diff: (number, number) -> number,
	label: string
): boolean
	if expired(ctx) then
		return false
	elseif ctx.holds() then
		return true
	end
	local before, initial = read(), target()
	if before == nil or initial == nil then
		return false
	end
	local cal = if diff(before, initial) < 0 then -CameraAim.CALIBRATION_UNITS else CameraAim.CALIBRATION_UNITS
	ctx.pan(cal)
	if expired(ctx) then
		return false
	end
	local after = restDegrees(read, ctx, diff)
	if after == nil then
		return not expired(ctx) and ctx.holds()
	end
	local moved = diff(before, after)
	if math.abs(moved) < CameraAim.MIN_CALIBRATION_DEGREES then
		if ctx.log then
			ctx.log(("[camera-aim] label=%s calibration moved %.2f degrees; pan inert"):format(label, moved))
		end
		return ctx.holds()
	end
	local perUnit = moved / cal
	for pass = 1, CameraAim.MAX_PASSES do
		if expired(ctx) then
			return false
		elseif ctx.holds() then
			return true
		end
		local cur, want = read(), target()
		if cur == nil or want == nil then
			return false
		end
		local d = diff(cur, want)
		if math.abs(d) < CameraAim.DEAD_ZONE_DEGREES then
			return ctx.holds()
		end
		local cap = math.min(CameraAim.MAX_PASS_UNITS, CameraAim.MAX_PASS_DEGREES / math.abs(perUnit))
		local u = math.clamp(d / perUnit, -cap, cap)
		ctx.pan(u)
		if expired(ctx) then
			return false
		end
		local settled = restDegrees(read, ctx, diff)
		if expired(ctx) then
			return false
		end
		local turned = if settled ~= nil then diff(cur, settled) else 0
		if ctx.log then
			ctx.log(
				("[camera-aim] label=%s pass=%d delta=%.1f units=%.3f perUnit=%.3f turned=%.1f holds=%s"):format(
					label,
					pass,
					d,
					u,
					perUnit,
					turned,
					tostring(ctx.holds())
				)
			)
		end
		if math.abs(turned) < CameraAim.MIN_MOVED_DEGREES then
			return ctx.holds()
		end
		perUnit = turned / u
	end
	return not expired(ctx) and ctx.holds()
end

function CameraAim.aimAtPoint(ctx: Context, label: string): boolean
	return aimDegrees(ctx, ctx.yawDegrees, ctx.bearingDegrees, CameraAim.signedYawDelta, label)
end

local function signedPitchDelta(from: number, to: number): number
	return to - from
end

function CameraAim.aimPitchAtPoint(ctx: PitchContext, label: string): boolean
	return aimDegrees(ctx, ctx.pitchDegrees, ctx.elevationDegrees, signedPitchDelta, label)
end

function CameraAim.aimWithRecovery(r: Recovery, record: ((string) -> ())?): boolean
	for attempt = 1, CameraAim.RECOVERY_ATTEMPTS do
		if r.abandoned() or r.aim() then
			return true
		elseif attempt < CameraAim.RECOVERY_ATTEMPTS then
			if record then
				record(("camera_recovery:%d"):format(attempt))
			end
			r.zoomOut()
			r.settle()
		end
	end
	return false
end

return CameraAim
