--!strict

local Shape = require "../core/shape"
local WalkArrival = require "./walk-arrival"

export type Point3 = WalkArrival.Point3
export type Subject = {
	read center: Point3,
	read right: Point3,
	read up: Point3,
	read width: number,
	read height: number,
}
export type Sight = { read eye: Point3, read subject: Subject, read blocker: (from: Point3, to: Point3) -> string? }
export type SightReading = { rays: number, hidden: number, share: number, blockers: { [string]: number } }
export type TrackerOptions = {
	read minimumStuds: number?,
	read share: number?,
	read windowSeconds: number?,
	read gapSeconds: number?,
	read focusJumpStuds: number?,
}
export type Correction = { at: number, from: number, to: number }
export type Tracker = {
	push: (at: number, distance: number, focusJump: number, free: boolean) -> Correction?,
	summary: () -> { corrections: number, freeSeconds: number, perMinute: number },
}

local GRID = { -0.35, -0.175, 0, 0.175, 0.35 }

local function insideEllipsoid(point: Point3, radii: Point3): boolean
	return radii.X > 0
		and radii.Y > 0
		and radii.Z > 0
		and (point.X / radii.X) ^ 2 + (point.Y / radii.Y) ^ 2 + (point.Z / radii.Z) ^ 2 <= 1
end

local function ellipsoidEntry(origin: Point3, reach: Point3, radii: Point3): number?
	if radii.X <= 0 or radii.Y <= 0 or radii.Z <= 0 then
		return nil
	end
	local px, py, pz = origin.X / radii.X, origin.Y / radii.Y, origin.Z / radii.Z
	local qx, qy, qz = reach.X / radii.X, reach.Y / radii.Y, reach.Z / radii.Z
	local a, c = qx * qx + qy * qy + qz * qz, px * px + py * py + pz * pz - 1
	if c <= 0 then
		return 0
	elseif a < 1e-12 then
		return nil
	end
	local b = 2 * (px * qx + py * qy + pz * qz)
	local discriminant = b * b - 4 * a * c
	if discriminant < 0 then
		return nil
	end
	local at = (-b - math.sqrt(discriminant)) / (2 * a)
	return if at >= 0 and at <= 1 then at else nil
end

local function boxEntry(origin: Point3, reach: Point3, half: Point3): number?
	local lower, upper = 0, 1
	for _, axis in { { origin.X, reach.X, half.X }, { origin.Y, reach.Y, half.Y }, { origin.Z, reach.Z, half.Z } } do
		local from, delta, extent = axis[1], axis[2], axis[3]
		if math.abs(delta) < 1e-9 then
			if math.abs(from) > extent then
				return nil
			end
			continue
		end
		local first, second = (-extent - from) / delta, (extent - from) / delta
		lower = math.max(lower, math.min(first, second))
		upper = math.min(upper, math.max(first, second))
		if lower > upper then
			return nil
		end
	end
	return lower
end

local function sight(options: Sight): SightReading
	local subject = options.subject
	assert(subject.width >= 0 and subject.height >= 0, "a sight subject needs a nonnegative size")
	local center, right, up = subject.center, subject.right, subject.up
	local reading: SightReading = { rays = 0, hidden = 0, share = 0, blockers = {} }
	for _, across in GRID do
		for _, rise in GRID do
			local x, y = across * subject.width, rise * subject.height
			local name = options.blocker(options.eye, {
				X = center.X + right.X * x + up.X * y,
				Y = center.Y + right.Y * x + up.Y * y,
				Z = center.Z + right.Z * x + up.Z * y,
			})
			reading.rays += 1
			if name ~= nil then
				reading.hidden += 1
				reading.blockers[name] = (reading.blockers[name] or 0) + 1
			end
		end
	end
	reading.share = reading.hidden / reading.rays
	return reading
end

local function tracker(options: TrackerOptions?): Tracker
	local settings: TrackerOptions = options or {}
	local minimum = Shape.nonnegativeNumber(settings.minimumStuds or 1.5, "tracker minimumStuds")
	local share = Shape.nonnegativeNumber(settings.share or 0.25, "tracker share")
	local window = Shape.nonnegativeNumber(settings.windowSeconds or 0.2, "tracker windowSeconds")
	local rest = Shape.nonnegativeNumber(settings.gapSeconds or 0.5, "tracker gapSeconds")
	local jump = Shape.nonnegativeNumber(settings.focusJumpStuds or 4, "tracker focusJumpStuds")
	local held: { { at: number, distance: number } } = {}
	local last, corrections, free, before: number? = -math.huge, 0, 0, nil
	return {
		push = function(at: number, distance: number, focusJump: number, isFree: boolean): Correction?
			if before ~= nil then
				assert(at >= before, "camera samples must be in time order")
				free += if isFree then at - before else 0
			end
			before = at
			if not isFree or focusJump > jump then
				table.clear(held)
				return nil
			end
			while #held > 0 and at - held[1].at > window do
				table.remove(held, 1)
			end
			local peak = distance
			for _, sample in held do
				peak = math.max(peak, sample.distance)
			end
			local found = peak > distance and peak - distance >= math.max(minimum, share * peak) and at - last >= rest
			if found then
				last = at
				corrections += 1
				table.clear(held)
			end
			table.insert(held, { at = at, distance = distance })
			return if found then { at = at, from = peak, to = distance } else nil
		end,
		summary = function()
			return {
				corrections = corrections,
				freeSeconds = free,
				perMinute = if free > 0 then corrections * 60 / free else 0,
			}
		end,
	}
end

return table.freeze {
	insideEllipsoid = insideEllipsoid,
	ellipsoidEntry = ellipsoidEntry,
	boxEntry = boxEntry,
	sight = sight,
	tracker = tracker,
}
