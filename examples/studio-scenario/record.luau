--!strict

local Core = require "../../src/core"
local Lute = require "../../src/lute"
local Scenario = require "../../src/scenario"
local Tour = require "./tour"

export type Options = {
	attach: Lute.StudioAttachOptions,
	place: Lute.ScenarioPlace,
	root: string,
	runPrefix: string,
	build: Core.EvidenceBuild,
	profiles: { string },
	lock: Lute.ScenarioLock?,
	now: (() -> number)?,
	wait: ((seconds: number) -> ())?,
}

local BARS: { [string]: Scenario.MetricBar } = {
	legSeconds = { max = 10 },
	arrivalStuds = { max = 1.5 },
}

local function record(options: Options): Lute.ScenarioSweep
	local viewports: { Lute.ScenarioViewport } = {}
	for _, name in options.profiles do
		table.insert(viewports, Lute.scenario.viewport.profile(name))
	end
	local function runId(view: Lute.ScenarioViewport): string
		return options.runPrefix .. "-" .. view.name
	end
	return Lute.scenario.sweep {
		attach = options.attach,
		place = options.place,
		lock = options.lock,
		root = options.root,
		scenarioId = "tour",
		requireClips = true,
		viewports = viewports,
		runId = runId,
		prepare = function(_session, directory, view)
			local id = runId(view)
			local commands = Lute.scenario.sources(Tour.NAMES, id, Scenario.checkpoints.FIELDS)
			return {
				directory = directory .. "/frames",
				expected = Tour.CHECKPOINTS,
				clips = { { from = "entrance", to = "display", name = "tour", leadSeconds = 0.5, tailSeconds = 0.5 } },
				arm = ("workspace:SetAttribute(%q, %q)"):format(Tour.RUN_ATTRIBUTE, id),
				reset = ("workspace:SetAttribute(%q, nil)"):format(Tour.RUN_ATTRIBUTE),
				poll = commands.poll,
				release = commands.release,
				result = commands.result,
				deadlineSeconds = 120,
				pollSeconds = 0.25,
				now = options.now,
				wait = options.wait,
			},
				options.build
		end,
		judge = function(outcome, _directory, view)
			local decoded, result = pcall(Lute.parse, outcome.result or "")
			if not decoded or type(result) ~= "table" then
				return { ok = false, fields = { judgeDetail = "the tour published no result" } }
			end
			local fields = Core.shape.record(result, "tour result")
			local judged = Scenario.metrics.report(fields.metrics, BARS)
			return {
				ok = fields.ok == true and judged.ok,
				fields = {
					tourReason = fields.reason,
					unacknowledged = fields.unacknowledged,
					metricFailures = judged.failures,
				},
				metrics = Scenario.metrics.format { { check = "tour " .. view.name, lines = judged.lines } },
			}
		end,
	}
end

return record
