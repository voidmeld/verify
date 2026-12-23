--!strict

local Gallery = require "./gallery"
local Scenario = require "../../src/scenario"

export type Ports<N> = {
	runId: string,
	sink: Scenario.ReadbackSink<N>,
	attributes: (folder: N) -> Scenario.CheckpointAttributes,
	clock: Scenario.Clock,
	walk: (waypoint: Scenario.Waypoint<number>, index: number) -> (number, string),
	poses: () -> { Scenario.MotionSample },
	frame: () -> Scenario.PixelFrame?,
	encode: (value: unknown) -> string,
}

local NAMES: Scenario.ReadbackNames = { folder = "TourRun", run = "RunId", results = "Results", done = "Done" }
local RUN_ATTRIBUTE = "TourRunId"

local function run<N>(ports: Ports<N>): Scenario.RouteResult
	local folder = Scenario.readback.write(ports.sink, NAMES, ports.runId, nil)
	local emitter = Scenario.checkpoints.new {
		attributes = ports.attributes(folder),
		clock = ports.clock,
		timeoutSeconds = 20,
	}
	local series: { [string]: { number } } = {}
	local function record(name: string, value: number)
		local values = series[name]
		if values == nil then
			values = {}
			series[name] = values
		end
		table.insert(values, value)
	end
	local startedAt = emitter.activeNow()
	local result = Scenario.route.run(Gallery.route, {
		leg = function(waypoint: Scenario.Waypoint<number>, index: number): (number, string)
			local legAt = emitter.activeNow()
			local distance, reason = ports.walk(waypoint, index)
			record("legSeconds", emitter.activeNow() - legAt)
			record("arrivalStuds", distance)
			record("legJerk", Scenario.motion.smoothness(ports.poses()).jerk.rms)
			return distance, reason
		end,
		checkpoint = function(name: string): string
			local frame = ports.frame()
			if frame ~= nil then
				record("frameContrast", Scenario.pixels.measure(frame, { stride = 2 }).contrast.ratio)
			end
			return emitter.hold(name)
		end,
	})
	record("tourSeconds", emitter.activeNow() - startedAt)
	emitter.close()
	Scenario.readback.write(
		ports.sink,
		NAMES,
		ports.runId,
		ports.encode {
			unacknowledged = emitter.unacknowledged(),
			stoppedAt = result.stoppedAt,
			reason = result.reason,
			legs = result.legs,
			metrics = Scenario.metrics.reduceAll(series),
		}
	)
	return result
end

return table.freeze { NAMES = NAMES, RUN_ATTRIBUTE = RUN_ATTRIBUTE, run = run }
