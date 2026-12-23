--!strict

local WalkArrival = {
	STALL_WINDOW_SEC = 1.8,
	STALL_PROGRESS_STUDS = 4,
	MAX_RETRIES = 4,
	SIDESTEP_SEC = 0.3,
	STEERING_LOOKAHEAD_STUDS = 6,
	PATH_AGENT_RADIUS_STUDS = 2.5,
	PATH_WAYPOINT_TOLERANCE_STUDS = 0.5,
}

export type Tracker = { windowStartedAtSec: number, windowStartedDistance: number, retriesUsed: number }
export type ContinueVerdict = { kind: "continue", state: Tracker }
export type RetryVerdict = { kind: "retry", retryIndex: number, state: Tracker }
export type FailVerdict = { kind: "fail", state: Tracker }
export type Verdict = ContinueVerdict | RetryVerdict | FailVerdict
export type Point3 = { X: number, Y: number, Z: number }
export type Obstacle = { position: Point3, radiusStuds: number }
export type Stepper = () -> number
export type Sidestepper = (sign: number) -> ()

local function reset(elapsedSec: number, distanceStuds: number, retriesUsed: number): Tracker
	return { windowStartedAtSec = elapsedSec, windowStartedDistance = distanceStuds, retriesUsed = retriesUsed }
end

function WalkArrival.begin(initialDistanceStuds: number): Tracker
	return reset(0, initialDistanceStuds, 0)
end

function WalkArrival.advance(state: Tracker, elapsedSec: number, distanceStuds: number, progressStuds: number?): Verdict
	local progress = progressStuds or WalkArrival.STALL_PROGRESS_STUDS
	assert(progress > 0 and progress < math.huge, "walk progress must be positive and finite")
	if state.windowStartedDistance - distanceStuds >= progress then
		return { kind = "continue", state = reset(elapsedSec, distanceStuds, state.retriesUsed) }
	elseif elapsedSec - state.windowStartedAtSec < WalkArrival.STALL_WINDOW_SEC then
		return { kind = "continue", state = state }
	elseif state.retriesUsed >= WalkArrival.MAX_RETRIES then
		return { kind = "fail", state = state }
	end
	local retryIndex = state.retriesUsed + 1
	return { kind = "retry", retryIndex = retryIndex, state = reset(elapsedSec, distanceStuds, retryIndex) }
end

function WalkArrival.sidestepSign(retryIndex: number): number
	return if retryIndex % 2 == 1 then -1 else 1
end

function WalkArrival.reached(distanceStuds: number, toleranceStuds: number): boolean
	return distanceStuds <= toleranceStuds
end

function WalkArrival.footprintRadiusForSize(sizeX: number, sizeZ: number): number
	return math.sqrt(sizeX * sizeX + sizeZ * sizeZ) / 2
end

function WalkArrival.formatFailure(label: string, remainingStuds: number): string
	return ("Movement %s stopped %.1f studs short"):format(label, remainingStuds)
end

local function segment(a: Point3, b: Point3, p: Point3): (number, number, number, number, number)
	local dx, dz = b.X - a.X, b.Z - a.Z
	local len = math.sqrt(dx * dx + dz * dz)
	if len <= 1e-4 then
		return dx, dz, 0, 0, 0
	end
	local hx, hz = p.X - a.X, p.Z - a.Z
	return dx, dz, len, (hx * dx + hz * dz) / len, math.abs(hx * dz - hz * dx) / len
end

function WalkArrival.steeringPoint(start: Point3, destination: Point3, here: Point3): Point3
	local dx, dz, len, projected = segment(start, destination, here)
	if len == 0 then
		return destination
	end
	local along = math.clamp(projected + WalkArrival.STEERING_LOOKAHEAD_STUDS, 0, len) / len
	return { X = start.X + dx * along, Y = destination.Y, Z = start.Z + dz * along }
end

function WalkArrival.segmentRemaining(
	start: Point3,
	destination: Point3,
	here: Point3,
	corridorRadiusStuds: number
): (number, boolean)
	local _, _, len, projected, cross = segment(start, destination, here)
	if len == 0 then
		return 0, false
	end
	local r, along = math.max(0, corridorRadiusStuds), math.max(0, len - projected)
	return math.max(0, math.sqrt(along * along + cross * cross) - r), projected >= len + r and cross > r
end

function WalkArrival.passedWaypoint(wx: number, wz: number, hx: number, hz: number): boolean
	local dx, dz, reach = wx - hx, wz - hz, WalkArrival.PATH_AGENT_RADIUS_STUDS * 2
	return dx * dx + dz * dz <= reach * reach
end

function WalkArrival.standoffPoint(npc: Point3, facingFrom: Point3, standoff: number): Point3
	local dx, dz = facingFrom.X - npc.X, facingFrom.Z - npc.Z
	local mag, d = math.sqrt(dx * dx + dz * dz), math.max(0, standoff)
	local dirX, dirZ = if mag > 1e-3 then dx / mag else 0, if mag > 1e-3 then dz / mag else 1
	return { X = npc.X + dirX * d, Y = npc.Y, Z = npc.Z + dirZ * d }
end

function WalkArrival.arrivalVerticalDifference(
	walkerY: number,
	walkerFloorY: number?,
	npcY: number,
	npcFloorY: number?
): number
	return if walkerFloorY == nil or npcFloorY == nil
		then walkerY - npcY
		else (walkerY - walkerFloorY) - (npcY - npcFloorY)
end

function WalkArrival.horizontalStandoffForSphere(
	rangeStuds: number,
	margin: number,
	vertDiff: number,
	explicit: number?
): number?
	local r, vd = math.max(0, rangeStuds), math.abs(vertDiff)
	if vd > r then
		return nil
	end
	local reachable = math.sqrt(math.max(0, r * r - vd * vd))
	return math.clamp(if explicit ~= nil then explicit else reachable - margin, 0, reachable)
end

function WalkArrival.slideStandoffClear(
	standoff: Point3,
	npc: Point3,
	obstacles: { Obstacle },
	stepDegrees: number?
): Point3?
	local function blockedAt(x: number, z: number): boolean
		for _, o in obstacles do
			local r = o.radiusStuds
			if r > 0 then
				local dx, dz = x - o.position.X, z - o.position.Z
				if dx * dx + dz * dz < r * r then
					return true
				end
			end
		end
		return false
	end
	if not blockedAt(standoff.X, standoff.Z) then
		return standoff
	end
	local ox, oz = standoff.X - npc.X, standoff.Z - npc.Z
	if ox * ox + oz * oz < 1e-6 then
		return nil
	end
	local step = math.rad(stepDegrees or 15)
	for turn = 1, math.ceil((2 * math.pi) / step) do
		for sign = -1, 1, 2 do
			local cosA, sinA = math.cos(step * turn * sign), math.sin(step * turn * sign)
			local cx, cz = npc.X + ox * cosA - oz * sinA, npc.Z + ox * sinA + oz * cosA
			if not blockedAt(cx, cz) then
				return { X = cx, Y = standoff.Y, Z = cz }
			end
		end
	end
	return nil
end

function WalkArrival.run(stepper: Stepper, sidestep: Sidestepper, tol: number, nowSec: () -> number): (number, number)
	local startedAt, distance = nowSec(), stepper()
	local tracker = WalkArrival.begin(distance)
	while not WalkArrival.reached(distance, tol) do
		local verdict = WalkArrival.advance(tracker, nowSec() - startedAt, distance)
		tracker = verdict.state
		if verdict.kind == "fail" then
			break
		elseif verdict.kind == "retry" then
			sidestep(WalkArrival.sidestepSign(verdict.retryIndex))
		end
		distance = stepper()
	end
	return distance, tracker.retriesUsed
end

return WalkArrival
