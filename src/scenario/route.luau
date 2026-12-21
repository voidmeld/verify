--!strict

local WalkTraversal = require "./walk-traversal"

export type Waypoint<P> = { read name: string, read point: P, read checkpoint: string? }
export type Route<P> = { read waypoints: { Waypoint<P> }, read index: { [string]: number } }
export type Leg = {
	name: string,
	index: number,
	distance: number,
	reason: string,
	arrived: boolean,
	checkpoint: string?,
	held: string?,
}
export type Result = { ok: boolean, legs: { Leg }, unacknowledged: { string }, stoppedAt: string?, reason: string? }
export type Options<P> = {
	leg: (waypoint: Waypoint<P>, index: number) -> (number, string),
	checkpoint: ((name: string, waypoint: Waypoint<P>) -> string)?,
	from: string?,
	to: string?,
	onLeg: ((leg: Leg) -> ())?,
}

local ACKNOWLEDGED = "acknowledged"
local ARRIVED: { [string]: boolean } = { arrived = true, destination_reached = true }
table.freeze(ARRIVED)

local function define<P>(waypoints: { Waypoint<P> }): Route<P>
	assert(#waypoints > 0, "a route needs at least one waypoint")
	local index: { [string]: number } = {}
	local checkpoints: { [string]: string } = {}
	local copied: { Waypoint<P> } = {}
	for position, waypoint in waypoints do
		local name = waypoint.name
		assert(type(name) == "string" and name ~= "", ("waypoint %d needs a name"):format(position))
		assert(index[name] == nil, "waypoint " .. name .. " is defined twice")
		index[name] = position
		local checkpoint = waypoint.checkpoint
		if checkpoint ~= nil then
			assert(checkpoint ~= "", "waypoint " .. name .. " has an empty checkpoint")
			assert(
				checkpoints[checkpoint] == nil,
				("checkpoint %s belongs to both %s and %s"):format(checkpoint, tostring(checkpoints[checkpoint]), name)
			)
			checkpoints[checkpoint] = name
		end
		table.insert(copied, table.freeze { name = name, point = waypoint.point, checkpoint = checkpoint })
	end
	return table.freeze { waypoints = table.freeze(copied), index = table.freeze(index) }
end

local function position<P>(route: Route<P>, name: string?, fallback: number): number
	if name == nil then
		return fallback
	end
	local found = route.index[name]
	if found == nil then
		error("unknown waypoint " .. name, 0)
	end
	return found
end

local function slice<P>(route: Route<P>, from: string?, to: string?): { Waypoint<P> }
	local first, last = position(route, from, 1), position(route, to, #route.waypoints)
	assert(first <= last, "a route runs forward: " .. tostring(from) .. " comes after " .. tostring(to))
	return table.move(route.waypoints, first, last, 1, {})
end

local function run<P>(route: Route<P>, options: Options<P>): Result
	local legs: { Leg } = {}
	local unacknowledged: { string } = {}
	local offset = position(route, options.from, 1) - 1
	for step, waypoint in slice(route, options.from, options.to) do
		local distance, reason = options.leg(waypoint, offset + step)
		local leg: Leg = {
			name = waypoint.name,
			index = offset + step,
			distance = distance,
			reason = reason,
			arrived = ARRIVED[reason] == true,
			checkpoint = waypoint.checkpoint,
		}
		table.insert(legs, leg)
		local checkpoint = waypoint.checkpoint
		if leg.arrived and checkpoint ~= nil and options.checkpoint ~= nil then
			leg.held = options.checkpoint(checkpoint, waypoint)
			if leg.held ~= ACKNOWLEDGED then
				table.insert(unacknowledged, checkpoint)
			end
		end
		if options.onLeg then
			options.onLeg(leg)
		end
		if not leg.arrived then
			return {
				ok = false,
				legs = legs,
				unacknowledged = unacknowledged,
				stoppedAt = waypoint.name,
				reason = reason,
			}
		end
	end
	return { ok = true, legs = legs, unacknowledged = unacknowledged }
end

local function traversal<P, Q, D>(
	contextFor: (waypoint: Waypoint<P>, index: number) -> WalkTraversal.Context<Q, D>,
	options: WalkTraversal.Options
): (waypoint: Waypoint<P>, index: number) -> (number, string)
	return function(waypoint: Waypoint<P>, index: number): (number, string)
		return WalkTraversal.run(contextFor(waypoint, index), options)
	end
end

return table.freeze {
	ARRIVED = ARRIVED,
	ACKNOWLEDGED = ACKNOWLEDGED,
	define = define,
	slice = slice,
	run = run,
	traversal = traversal,
}
