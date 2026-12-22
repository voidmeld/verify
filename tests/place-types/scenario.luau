--!strict

local ReplicatedStorage = game:GetService "ReplicatedStorage"

local Scenario = require "../../src/scenario"

local NAMES = table.freeze { folder = "CourtyardRun", run = "Run", results = "Results", done = "Done" }
local FIELDS: Scenario.CheckpointFields = {
	STATE_ATTRIBUTE = "State",
	HELD_STATE = "held",
	CHECKPOINT_ATTRIBUTE = "Checkpoint",
	LAST_CHECKPOINT_ATTRIBUTE = "Released",
	ACK_ATTRIBUTE = "Ack",
}
local CLOCK: Scenario.Clock = { now = os.clock, sleep = task.wait }
local QUICK: Scenario.MetricLimit = { p90 = 0.5, count = 3 }
local LIMITS: Scenario.CheckLimits = { door_seconds = table.freeze(QUICK) }
local BY_CHECK: { read [string]: Scenario.CheckLimits } = { the_door_opens_quickly = table.freeze(LIMITS) }
local DECLARATION = table.freeze {
	limits = table.freeze(BY_CHECK),
	reported = table.freeze { "the_door_was_seen" },
}
local TIMES = table.freeze { 0.2, 0.3, 0.4 }
local SEEN: Scenario.ReportedCheck = { name = "the_door_was_seen", ok = true }
local ROWS = table.freeze { table.freeze(SEEN) }

local SINK = Scenario.readback.instances(Instance.new, ReplicatedStorage)

local folder = Scenario.readback.write(SINK, NAMES, "run-1", nil)
local names: Scenario.ReadbackNames = NAMES
local fields: Scenario.CheckpointFields = table.freeze(FIELDS)
local emitter = Scenario.checkpoints.new {
	attributes = Scenario.checkpoints.attributesOf(folder),
	clock = table.freeze(CLOCK),
	fields = fields,
	onHold = function(name: string)
		folder:SetAttribute("Frozen", name)
	end,
}
local outcome: Scenario.CheckpointOutcome = emitter.hold("door", 5)

Scenario.input.press(function(down: boolean)
	folder:SetAttribute("Door", down)
end, task.wait, 0.1)

local declaration: Scenario.CheckDeclaration = DECLARATION
local declared: Scenario.DeclaredChecks = Scenario.checks.define(declaration)
local summaries = Scenario.metrics.reduceAll({ door_seconds = TIMES }, { door_seconds = 0.5 })
local verdict = Scenario.checks.judge(declared, summaries, ROWS)
local report = Scenario.metrics.report(summaries, LIMITS)

return {
	names = names,
	outcome = outcome,
	ok = verdict.ok and report.ok,
	mean = Scenario.metrics.reduce(TIMES).mean,
}
