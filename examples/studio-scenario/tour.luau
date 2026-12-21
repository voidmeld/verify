--!strict

local Scenario = require "../../src/scenario"

export type Ports<N> = {
	runId: string,
	sink: Scenario.ReadbackSink<N>,
	attributes: (folder: N) -> Scenario.CheckpointAttributes,
	clock: Scenario.Clock,
	walk: (waypoint: Scenario.Waypoint<number>, index: number) -> (number, string),
	encode: (value: unknown) -> string,
}

local NAMES: Scenario.ReadbackNames = { folder = "TourRun", run = "RunId", results = "Results", done = "Done" }
local RUN_ATTRIBUTE = "TourRunId"
local CHECKPOINTS = { "entrance", "display" }

local route = Scenario.route.define {
	{ name = "entrance", point = 12, checkpoint = "entrance" },
	{ name = "hall", point = 30 },
	{ name = "display", point = 44, checkpoint = "display" },
}

local function run<N>(ports: Ports<N>): Scenario.RouteResult
	local folder = Scenario.readback.write(ports.sink, NAMES, ports.runId, nil)
	local emitter = Scenario.checkpoints.new {
		attributes = ports.attributes(folder),
		now = ports.clock.now,
		wait = ports.clock.sleep,
		timeoutSeconds = 20,
	}
	local legSeconds: { number } = {}
	local arrival: { number } = {}
	local result = Scenario.route.run(route, {
		leg = function(waypoint: Scenario.Waypoint<number>, index: number): (number, string)
			local startedAt = ports.clock.now()
			local distance, reason = ports.walk(waypoint, index)
			table.insert(legSeconds, ports.clock.now() - startedAt)
			table.insert(arrival, distance)
			return distance, reason
		end,
		checkpoint = function(name: string): string?
			return emitter.hold(name)
		end,
	})
	emitter.close()
	Scenario.readback.write(
		ports.sink,
		NAMES,
		ports.runId,
		ports.encode {
			ok = result.ok,
			stoppedAt = result.stoppedAt,
			reason = result.reason,
			legs = result.legs,
			metrics = Scenario.metrics.reduceAll { legSeconds = legSeconds, arrivalStuds = arrival },
		}
	)
	return result
end

return table.freeze { NAMES = NAMES, RUN_ATTRIBUTE = RUN_ATTRIBUTE, CHECKPOINTS = CHECKPOINTS, route = route, run = run }
