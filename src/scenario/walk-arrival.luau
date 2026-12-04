--!strict

local WalkArrival = {}

WalkArrival.STALL_WINDOW_SEC = 1.8
WalkArrival.STALL_PROGRESS_STUDS = 4
WalkArrival.MAX_RETRIES = 4
WalkArrival.SIDESTEP_SEC = 0.3
WalkArrival.STEERING_LOOKAHEAD_STUDS = 6
WalkArrival.PATH_AGENT_RADIUS_STUDS = 2.5
WalkArrival.PATH_WAYPOINT_TOLERANCE_STUDS = 0.5

export type Tracker = {
	windowStartedAtSec: number,
	windowStartedDistance: number,
	retriesUsed: number,
}

export type ContinueVerdict = {
	kind: "continue",
	state: Tracker,
}

export type RetryVerdict = {
	kind: "retry",
	retryIndex: number,
	state: Tracker,
}

export type FailVerdict = {
	kind: "fail",
	state: Tracker,
}

export type Verdict = ContinueVerdict | RetryVerdict | FailVerdict

local function resetWindow(elapsedSec: number, distanceStuds: number, retriesUsed: number): Tracker
	return {
		windowStartedAtSec = elapsedSec,
		windowStartedDistance = distanceStuds,
		retriesUsed = retriesUsed,
	}
end

function WalkArrival.begin(initialDistanceStuds: number): Tracker
	return resetWindow(0, initialDistanceStuds, 0)
end

function WalkArrival.advance(state: Tracker, elapsedSec: number, distanceStuds: number, progressStuds: number?): Verdict
	local progress = progressStuds or WalkArrival.STALL_PROGRESS_STUDS
	assert(progress > 0 and progress < math.huge, "walk progress must be positive and finite")
	if state.windowStartedDistance - distanceStuds >= progress then
		return {
			kind = "continue",
			state = resetWindow(elapsedSec, distanceStuds, state.retriesUsed),
		}
	end

	if elapsedSec - state.windowStartedAtSec < WalkArrival.STALL_WINDOW_SEC then
		return {
			kind = "continue",
			state = state,
		}
	end

	if state.retriesUsed >= WalkArrival.MAX_RETRIES then
		return {
			kind = "fail",
			state = state,
		}
	end

	local retryIndex = state.retriesUsed + 1
	return {
		kind = "retry",
		retryIndex = retryIndex,
		state = resetWindow(elapsedSec, distanceStuds, retryIndex),
	}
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
export type Point3 = {
	X: number,
	Y: number,
	Z: number,
}

function WalkArrival.steeringPoint(start: Point3, destination: Point3, here: Point3): Point3
	local dx, dz = destination.X - start.X, destination.Z - start.Z
	local length = math.sqrt(dx * dx + dz * dz)
	if length <= 1e-4 then
		return destination
	end
	local projected = ((here.X - start.X) * dx + (here.Z - start.Z) * dz) / length
	local along = math.clamp(projected + WalkArrival.STEERING_LOOKAHEAD_STUDS, 0, length)
	return { X = start.X + dx * along / length, Y = destination.Y, Z = start.Z + dz * along / length }
end

function WalkArrival.segmentRemaining(
	start: Point3,
	destination: Point3,
	here: Point3,
	corridorRadiusStuds: number
): (number, boolean)
	local dx, dz = destination.X - start.X, destination.Z - start.Z
	local length = math.sqrt(dx * dx + dz * dz)
	if length <= 1e-4 then
		return 0, false
	end
	local projected = ((here.X - start.X) * dx + (here.Z - start.Z) * dz) / length
	local crossTrack = math.abs((here.X - start.X) * dz - (here.Z - start.Z) * dx) / length
	local radius = math.max(0, corridorRadiusStuds)
	local along = math.max(0, length - projected)
	return math.max(0, math.sqrt(along * along + crossTrack * crossTrack) - radius),
		projected >= length + radius and crossTrack > radius
end

function WalkArrival.passedWaypoint(waypointX: number, waypointZ: number, hereX: number, hereZ: number): boolean
	local dx, dz = waypointX - hereX, waypointZ - hereZ
	local reach = WalkArrival.PATH_AGENT_RADIUS_STUDS * 2
	return dx * dx + dz * dz <= reach * reach
end

export type Obstacle = {
	position: Point3,
	radiusStuds: number,
}

function WalkArrival.standoffPoint(npcPosition: Point3, facingFrom: Point3, standoffDistanceStuds: number): Point3
	local dx = facingFrom.X - npcPosition.X
	local dz = facingFrom.Z - npcPosition.Z
	local magnitude = math.sqrt(dx * dx + dz * dz)
	local dirX, dirZ = 0, 1
	if magnitude > 1e-3 then
		dirX, dirZ = dx / magnitude, dz / magnitude
	end
	local distance = math.max(0, standoffDistanceStuds)
	return {
		X = npcPosition.X + dirX * distance,
		Y = npcPosition.Y,
		Z = npcPosition.Z + dirZ * distance,
	}
end

function WalkArrival.arrivalVerticalDifference(
	walkerY: number,
	walkerFloorY: number?,
	npcY: number,
	npcFloorY: number?
): number
	if walkerFloorY == nil or npcFloorY == nil then
		return walkerY - npcY
	end
	return (walkerY - walkerFloorY) - (npcY - npcFloorY)
end

function WalkArrival.horizontalStandoffForSphere(
	promptRangeStuds: number,
	marginStuds: number,
	verticalDifferenceStuds: number,
	explicitStandoffDistanceStuds: number?
): number?
	local promptRange = math.max(0, promptRangeStuds)
	local verticalDifference = math.abs(verticalDifferenceStuds)
	if verticalDifference > promptRange then
		return nil
	end
	local reachableRadius = math.sqrt(math.max(0, promptRange * promptRange - verticalDifference * verticalDifference))
	if explicitStandoffDistanceStuds ~= nil then
		return math.clamp(explicitStandoffDistanceStuds, 0, reachableRadius)
	end
	return math.clamp(reachableRadius - marginStuds, 0, reachableRadius)
end

function WalkArrival.slideStandoffClear(
	standoffPosition: Point3,
	npcPosition: Point3,
	obstacles: { Obstacle },
	stepDegrees: number?
): Point3?
	local function blockedAt(x: number, z: number): boolean
		for _, obstacle in obstacles do
			local dx = x - obstacle.position.X
			local dz = z - obstacle.position.Z
			if math.sqrt(dx * dx + dz * dz) < obstacle.radiusStuds then
				return true
			end
		end
		return false
	end

	if not blockedAt(standoffPosition.X, standoffPosition.Z) then
		return standoffPosition
	end

	local offsetX = standoffPosition.X - npcPosition.X
	local offsetZ = standoffPosition.Z - npcPosition.Z
	local radius = math.sqrt(offsetX * offsetX + offsetZ * offsetZ)
	if radius < 1e-3 then
		return nil
	end

	local step = math.rad(stepDegrees or 15)
	local steps = math.ceil((2 * math.pi) / step)
	for turn = 1, steps do
		for sign = -1, 1, 2 do
			local angle = step * turn * sign
			local cosA, sinA = math.cos(angle), math.sin(angle)
			local candidateX = npcPosition.X + (offsetX * cosA - offsetZ * sinA)
			local candidateZ = npcPosition.Z + (offsetX * sinA + offsetZ * cosA)
			if not blockedAt(candidateX, candidateZ) then
				return { X = candidateX, Y = standoffPosition.Y, Z = candidateZ }
			end
		end
	end
	return nil
end

export type Stepper = () -> number
export type Sidestepper = (sign: number) -> ()

function WalkArrival.run(
	stepper: Stepper,
	sidestep: Sidestepper,
	toleranceStuds: number,
	nowSec: () -> number
): (number, number)
	local startedAt = nowSec()
	local distance = stepper()
	local tracker = WalkArrival.begin(distance)
	while not WalkArrival.reached(distance, toleranceStuds) do
		local elapsed = nowSec() - startedAt
		local verdict = WalkArrival.advance(tracker, elapsed, distance)
		tracker = verdict.state
		if verdict.kind == "fail" then
			break
		end
		if verdict.kind == "retry" then
			sidestep(WalkArrival.sidestepSign(verdict.retryIndex))
		end
		distance = stepper()
	end
	return distance, tracker.retriesUsed
end

return WalkArrival
