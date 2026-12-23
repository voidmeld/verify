--!strict

local Route = require "./route"
local Shape = require "../core/shape"
local WalkArrival = require "./walk-arrival"

export type Point3 = WalkArrival.Point3
export type Step = { read point: Point3, read action: string? }
export type Path = {
	read status: "ok" | "unreachable" | "timed_out",
	read steps: { read [number]: Step }?,
	read detail: string?,
}
export type Leg = { start: Point3, point: Point3, action: string?, index: number, final: boolean, seconds: number }
export type Context = {
	read now: () -> number,
	read position: () -> Point3?,
	read target: () -> Point3?,
	read path: (from: Point3, to: Point3, seconds: number) -> Path,
	read leg: (leg: Leg) -> (number, string),
}
export type Options = {
	read tolerance: number,
	read maxSeconds: number,
	read budget: ((studs: number) -> number)?,
	read standoff: number?,
	read height: number?,
	read drift: number?,
	read maxReplans: number?,
	read maxUnreachable: number?,
}
export type Outcome = {
	ok: boolean,
	reason: string,
	detail: string?,
	remaining: number,
	planned: number,
	allowedSeconds: number,
	seconds: number,
	legs: number,
	requests: number,
	shortened: number,
	replans: number,
}

type Plan = { steps: { Step }, target: Point3, goal: Point3, partial: boolean }
type Refusal = { reason: string, detail: string? }

local BEARINGS = table.freeze { 0, 45, -45, 90, -90, 135, -135, 180 }

local function flat(a: Point3, b: Point3): number
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function apart(a: Point3, b: Point3): number
	local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function run(context: Context, options: Options): Outcome
	local tolerance = options.tolerance
	assert(Shape.finite(tolerance) and tolerance > 0, "a path walk needs a positive tolerance")
	assert(Shape.finite(options.maxSeconds) and options.maxSeconds > 0, "a path walk needs a positive maxSeconds")
	local standoff = Shape.nonnegativeNumber(options.standoff or 0, "path walk standoff")
	local height = Shape.nonnegativeNumber(options.height or 8, "path walk height")
	local drift = Shape.nonnegativeNumber(options.drift or tolerance, "path walk drift")
	local maxReplans = Shape.nonnegativeNumber(options.maxReplans or 4, "path walk maxReplans")
	local maxUnreachable = options.maxUnreachable or 3
	assert(maxUnreachable >= 1 and maxUnreachable % 1 == 0, "path walk maxUnreachable must be a positive whole number")
	local began, reach, unreachable = context.now(), math.huge, 0
	local outcome: Outcome = {
		ok = false,
		reason = "",
		remaining = math.huge,
		planned = 0,
		allowedSeconds = options.maxSeconds,
		seconds = 0,
		legs = 0,
		requests = 0,
		shortened = 0,
		replans = 0,
	}
	local function left(): number
		return outcome.allowedSeconds - (context.now() - began)
	end
	local function finish(reason: string, detail: string?): Outcome
		outcome.ok, outcome.reason, outcome.detail, outcome.seconds =
			reason == "arrived", reason, detail, context.now() - began
		return outcome
	end
	local function arrived(here: Point3, target: Point3): boolean
		outcome.remaining = math.abs(flat(here, target) - standoff)
		return outcome.remaining <= tolerance and math.abs(here.Y - target.Y) <= height
	end
	local function plan(here: Point3, target: Point3): (Plan?, Refusal?)
		local ring = if standoff > 0 then WalkArrival.standoffPoint(target, here, standoff) else target
		local bearing = 1
		local function shorten(d: number): boolean
			reach = math.min(reach, d) / 2
			if reach < 8 then
				return false
			end
			outcome.shortened += 1
			return true
		end
		while true do
			local cos, sin = math.cos(math.rad(BEARINGS[bearing])), math.sin(math.rad(BEARINGS[bearing]))
			local rx, rz = ring.X - target.X, ring.Z - target.Z
			local goal: Point3 = { X = target.X + rx * cos - rz * sin, Y = ring.Y, Z = target.Z + rx * sin + rz * cos }
			local distance = apart(here, goal)
			local partial = reach < distance
			local part = if partial then reach / distance else 1
			local asked: Point3 = if partial
				then {
					X = here.X + (goal.X - here.X) * part,
					Y = here.Y + (goal.Y - here.Y) * part,
					Z = here.Z + (goal.Z - here.Z) * part,
				}
				else goal
			outcome.requests += 1
			local found = context.path(here, asked, left())
			local steps = found.steps or {}
			if found.status == "ok" and #steps > 0 then
				local kept: { Step } = {}
				for _, step in steps do
					if #kept > 0 or flat(here, step.point) > WalkArrival.PATH_WAYPOINT_TOLERANCE_STUDS then
						kept[#kept + 1] = step
					end
				end
				if #kept == 0 then
					kept[1] = { point = asked }
				end
				return { steps = kept, target = target, goal = goal, partial = partial }, nil
			elseif left() <= 0 then
				return nil, { reason = "out_of_time", detail = found.detail }
			elseif found.status == "timed_out" then
				if not shorten(distance) then
					return nil, { reason = "path_timed_out", detail = found.detail }
				end
			elseif not partial and standoff > 0 and bearing < #BEARINGS then
				bearing += 1
			else
				unreachable += if partial then 0 else 1
				bearing = 1
				if unreachable >= maxUnreachable or not shorten(apart(here, ring)) then
					return nil,
						{ reason = if unreachable > 0 then "unreachable" else "path_timed_out", detail = found.detail }
				end
			end
		end
	end
	local function follow(planned: Plan, here: Point3): string
		local start = here
		for index, step in planned.steps do
			outcome.legs += 1
			local _, reason = context.leg {
				start = start,
				point = step.point,
				action = step.action,
				index = index,
				final = index == #planned.steps and not planned.partial,
				seconds = math.max(0, left()),
			}
			if not Route.ARRIVED[reason] then
				return reason
			end
			start = step.point
			local target = context.target()
			if left() <= 0 or target == nil or apart(target, planned.target) > drift then
				return "retarget"
			end
		end
		return if planned.partial then "partial" else "settled_outside"
	end
	while true do
		local here, target = context.position(), context.target()
		if here == nil then
			return finish "walker_lost"
		elseif target == nil then
			return finish "target_lost"
		elseif arrived(here, target) then
			return finish(if left() < 0 then "out_of_time" else "arrived")
		elseif left() <= 0 then
			return finish "out_of_time"
		end
		local planned, refusal = plan(here, target)
		if planned == nil then
			return finish(if refusal then refusal.reason else "unreachable", if refusal then refusal.detail else nil)
		end
		if outcome.planned == 0 then
			local sum, at = 0, here
			for _, step in planned.steps do
				sum += apart(at, step.point)
				at = step.point
			end
			outcome.planned = sum + apart(at, planned.goal)
			if options.budget ~= nil then
				outcome.allowedSeconds = math.min(
					options.maxSeconds,
					Shape.nonnegativeNumber(options.budget(outcome.planned), "path walk budget")
				)
			end
		end
		local reason = follow(planned, here)
		local moved = context.position()
		local still = moved ~= nil and apart(moved, here) < WalkArrival.PATH_WAYPOINT_TOLERANCE_STUDS
		if reason == "partial" and not still then
			reach *= 2
		elseif reason ~= "retarget" and moved ~= nil and not arrived(moved, target) and left() > 0 then
			if outcome.replans >= maxReplans then
				return finish(if reason == "partial" then "stalled" else reason)
			end
			outcome.replans += 1
		end
	end
end

return table.freeze { run = run }
