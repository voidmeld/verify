--!strict

local Core = require "../src/core"

local door = { open = false, lost = false }

local runner = Core.steps.new {
	collect = true,
	recover = function(_message: string, _name: string): (string, string?)
		return Core.steps.recovery {
			deadlineExceeded = false,
			subjectAlive = not door.lost,
			sameSubject = not door.lost,
			replaced = false,
		},
			nil
	end,
}

runner.step("open", nil, function()
	error("door stuck", 0)
end)
runner.step("enter", { "open" }, function()
	door.open = true
end)
runner.step("look around", nil, function()
	assert(not door.open, "the room was entered without opening the door")
end)

local report = runner.report()
assert(report.passed == 1, "the independent step still runs")
assert(report.failed[1] == "open" and report.skipped[1] == "enter", "the dependent step is skipped")
print(runner.failureSummary())
