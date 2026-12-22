--!strict

local ReplicatedStorage = game:GetService "ReplicatedStorage"

local Scenario = require "../../src/scenario"

local NAMES = table.freeze { folder = "CourtyardRun", run = "Run", results = "Results", done = "Done" }
local FIELDS = table.freeze {
	STATE_ATTRIBUTE = "State",
	HELD_STATE = "held",
	CHECKPOINT_ATTRIBUTE = "Checkpoint",
	LAST_CHECKPOINT_ATTRIBUTE = "Released",
	ACK_ATTRIBUTE = "Ack",
}
local CLOCK = table.freeze { now = os.clock, sleep = task.wait }
local QUICK = table.freeze { p90 = 0.5, count = 3 }
local LIMITS: Scenario.CheckLimits = { door_seconds = QUICK }
local BY_CHECK: { read [string]: Scenario.CheckLimits } = { the_door_opens_quickly = table.freeze(LIMITS) }
local DECLARATION = table.freeze {
	limits = table.freeze(BY_CHECK),
	reported = table.freeze { "the_door_was_seen" },
}
local TIMES = table.freeze { 0.2, 0.3, 0.4 }
local ROWS = table.freeze { table.freeze { name = "the_door_was_seen", ok = true } }

local function sink(): Scenario.ReadbackSink<Folder>
	return {
		createFolder = function(name: string): Folder
			local folder = Instance.new "Folder"
			folder.Name = name
			folder.Parent = ReplicatedStorage
			return folder
		end,
		writeString = function(folder: Folder, name: string, value: string)
			local entry = Instance.new "StringValue"
			entry.Name, entry.Value, entry.Parent = name, value, folder
		end,
		writeBool = function(folder: Folder, name: string, value: boolean)
			local entry = Instance.new "BoolValue"
			entry.Name, entry.Value, entry.Parent = name, value, folder
		end,
	}
end

local folder = Scenario.readback.write(sink(), NAMES, "run-1", nil)
local names: Scenario.ReadbackNames = NAMES
local fields: Scenario.CheckpointFields = FIELDS
local emitter = Scenario.checkpoints.new {
	attributes = Scenario.checkpoints.attributesOf(folder),
	clock = CLOCK,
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
