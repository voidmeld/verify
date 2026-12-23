--!strict
local Types = require "./place-types"
local Vectors = require "./datatypes/vector"

type Vec = Vectors.Vector3Value
export type Compute = (origin: Vec, destination: Vec, parameters: unknown) -> { Vec }?
type Waypoint = { Position: Vec, Action: unknown, Label: string }

local function finite(p: Vec)
	assert((p.X * 0 + p.Y * 0 + p.Z * 0) == 0, "path coordinates must be finite")
end

local function install(engine: Types.Engine, compute: Compute)
	local env, dt = engine.environment, engine.datatypes
	local paths: { [Types.Instance]: { parameters: unknown, waypoints: { Waypoint } } } = setmetatable(
		{},
		{ __mode = "k" }
	)
	env.fake("PathfindingService.CreatePath", function(_: Types.Instance, params: unknown): Types.Instance
		assert(params == nil or type(params) == "table", "path parameters must be a table")
		local path = engine.newInstance("Path", true)
		paths[path] = { parameters = if type(params) == "table" then table.clone(params) else {}, waypoints = {} }
		env.poke(path, "Status", dt.Enum.PathStatus.NoPath)
		return path
	end)
	env.fake("Path.ComputeAsync", function(path: Types.Instance, rawOrigin: unknown, rawDest: unknown)
		local state = assert(paths[path], "path has no configured computation host")
		local origin, dest = Vectors.expect3(rawOrigin, 1), Vectors.expect3(rawDest, 2)
		finite(origin)
		finite(dest)
		state.waypoints = {}
		env.poke(path, "Status", dt.Enum.PathStatus.NoPath)
		local points = compute(origin, dest, state.parameters)
		if points == nil then
			return
		end
		assert(#points >= 2, "configured path requires origin and destination")
		assert(points[1] == origin and points[#points] == dest, "configured path endpoints do not match")
		local wps: { Waypoint } = {}
		for _, pt in points do
			finite(pt)
			wps[#wps + 1] = { Position = pt, Action = dt.Enum.PathWaypointAction.Walk, Label = "" }
		end
		state.waypoints = wps
		env.poke(path, "Status", dt.Enum.PathStatus.Success)
	end)
	env.fake("Path.GetWaypoints", function(path: Types.Instance): { Waypoint }
		local state = assert(paths[path], "path has no configured computation host")
		local out: { Waypoint } = {}
		for _, wp in state.waypoints do
			out[#out + 1] = table.clone(wp)
		end
		return out
	end)
end

return { install = install }
