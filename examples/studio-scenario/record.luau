--!strict

local Core = require "../../src/core"
local Gallery = require "./gallery"
local Lute = require "../../src/lute"
local Scenario = require "../../src/scenario"
local Tour = require "./tour"

export type Options = {
	attach: Lute.StudioAttachOptions,
	place: Lute.ScenarioPlace,
	root: string,
	runPrefix: string,
	build: Core.EvidenceBuild,
	lock: Lute.ScenarioLock?,
	now: (() -> number)?,
	wait: ((seconds: number) -> ())?,
}

local ARM = [[
game:GetService("Lighting").ClockTime = %d
workspace:SetAttribute(%q, %q)]]

local FROM_OBSERVERS: { [string]: string } = { largestStep = "steps", welcomed = "welcome" }

local function observed(outcome: Lute.StudioCheckpointOutcome, name: string): number?
	for _, observation in outcome.observations do
		if observation.name == name and observation.text ~= nil then
			return tonumber(observation.text)
		end
	end
	return nil
end

local function judge(outcome: Lute.StudioCheckpointOutcome, hour: string | number): Lute.ScenarioJudgment
	local published = Core.shape.record(Lute.parse(outcome.result or "{}"), "tour result")
	local measurements = Scenario.metrics.decode(published.metrics or {})
	for metric, observer in FROM_OBSERVERS do
		local value = observed(outcome, observer)
		if value ~= nil then
			measurements[metric] = Scenario.metrics.reduce { value }
		end
	end
	local rows: { Scenario.ReportedCheck } = {}
	local unacknowledged = published.unacknowledged
	if type(unacknowledged) == "table" then
		local missed: { string } = {}
		for _, name in unacknowledged do
			table.insert(missed, tostring(name))
		end
		table.insert(rows, {
			name = "every_hold_was_captured",
			ok = #missed == 0,
			detail = if #missed == 0 then nil else "no driver acknowledged " .. table.concat(missed, ", "),
		})
	end
	local clock = observed(outcome, "clock")
	if clock ~= nil then
		table.insert(rows, {
			name = "lamps_follow_the_hour",
			ok = clock == hour,
			detail = ("the clock read %s at the display"):format(tostring(clock)),
		})
	end
	return {
		fields = { stoppedAt = published.stoppedAt, stopReason = published.reason },
		measurements = measurements,
		rows = rows,
	}
end

local function record(options: Options): Lute.ScenarioSweep
	local viewports: { Lute.ScenarioViewport } = {}
	for _, name in Gallery.profiles do
		table.insert(viewports, Lute.scenario.viewport.profile(name))
	end
	local function runId(case: Lute.ScenarioCase): string
		return options.runPrefix .. "-" .. case.name
	end
	return Lute.scenario.sweep {
		attach = options.attach,
		place = options.place,
		lock = options.lock,
		root = options.root,
		scenarioId = Gallery.id,
		requireClips = true,
		viewports = viewports,
		axes = { { name = "hour", values = Gallery.hours } },
		checks = function()
			return Gallery.checks
		end,
		runId = function(_, case)
			return runId(case)
		end,
		prepare = function(_session, directory, _view, case)
			local id = runId(case)
			local commands = Lute.scenario.sources(Tour.NAMES, id, Scenario.checkpoints.FIELDS)
			return {
				directory = directory .. "/frames",
				expected = Gallery.checkpoints,
				clips = Gallery.clips,
				observers = Gallery.observers,
				arm = ARM:format(case.values.hour, Tour.RUN_ATTRIBUTE, id),
				reset = ("workspace:SetAttribute(%q, nil)"):format(Tour.RUN_ATTRIBUTE),
				poll = commands.poll,
				release = commands.release,
				result = commands.result,
				deadlineSeconds = Gallery.seconds,
				pollSeconds = 0.25,
				now = options.now,
				wait = options.wait,
			},
				options.build
		end,
		judge = function(outcome, _directory, _view, case)
			return judge(outcome, case.values.hour)
		end,
	}
end

return record
