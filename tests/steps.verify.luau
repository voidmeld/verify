--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Core = require "../src/core"
local Steps = require "../src/core/steps"

local function statuses(report: Steps.Report): string
	local parts: { string } = {}
	for _, row in report.rows do
		table.insert(parts, row.step .. "=" .. row.status)
	end
	return table.concat(parts, ",")
end

local function continued(): (string, string?)
	return "continued", nil
end

describe("dependent steps", function()
	it("propagates the first failure unchanged when collection is off", function()
		local runner = Core.steps.new { collect = false }
		local ran: { string } = {}
		runner.step("a", nil, function()
			table.insert(ran, "a")
		end)
		local function broken(): ()
			error("b broke", 0)
		end
		local ok, failure = pcall(runner.step, "b", nil, broken)
		expect(ok):toBe(false)
		expect(failure):toBe "b broke"
		expect(#ran):toBe(1)
		expect(runner.passed "a"):toBe(true)
		expect(runner.failureSummary()):toBeNil()
		expect(#runner.report().rows):toBe(0)
	end)

	it("records a failed step and keeps running the independent steps after it", function()
		local runner = Core.steps.new { collect = true, recover = continued }
		local ran: { string } = {}
		expect(runner.step("walk", nil, function()
			error("walk stalled", 0)
		end)):toBe(false)
		expect(runner.step("talk", nil, function()
			table.insert(ran, "talk")
		end)):toBe(true)
		local report = runner.report()
		expect(statuses(report)):toBe "walk=failed,talk=passed"
		expect(report.rows[1].error):toBe "walk stalled"
		expect(report.rows[1].recovery):toBe "continued"
		expect(report.rows[2].afterFailure):toBe "walk"
		expect(report.passed):toBe(1)
		expect(#ran):toBe(1)
		expect(runner.failureSummary()):toBe "1 failed step(s): walk: walk stalled"
	end)

	it("skips a step whose prerequisite failed or was itself skipped, naming the blocker", function()
		local runner = Core.steps.new { collect = true, recover = continued }
		local ran = 0
		runner.step("accept", nil, function()
			error("no choice", 0)
		end)
		runner.step("gather", { "accept" }, function()
			ran += 1
		end)
		runner.step("turn_in", { "gather" }, function()
			ran += 1
		end)
		runner.step("unknown_need", { "never_declared" }, function()
			ran += 1
		end)
		runner.step("walk_home", nil, function()
			ran += 1
		end)
		local report = runner.report()
		expect(statuses(report)):toBe "accept=failed,gather=skipped,turn_in=skipped,unknown_need=skipped,walk_home=passed"
		expect(report.rows[2].blockedBy):toBe "accept:failed"
		expect(report.rows[3].blockedBy):toBe "gather:skipped"
		expect(report.rows[4].blockedBy):toBe "never_declared:not_run"
		expect(ran):toBe(1)
		expect(#report.failed):toBe(1)
		expect(#report.skipped):toBe(3)
	end)

	it("marks every step after a replacement recovery as an unsafe continuation", function()
		local runner = Core.steps.new {
			collect = true,
			recover = function(): (string, string?)
				return "replaced", "new subject at start"
			end,
		}
		runner.step("fight", nil, function()
			error("subject lost", 0)
		end)
		runner.step("walk", nil, function() end)
		local report = runner.report()
		expect(report.rows[1].recovery):toBe "replaced"
		expect(report.rows[1].recoveryDetail):toBe "new subject at start"
		expect(report.rows[2].status):toBe "passed"
		expect(report.rows[2].unsafe):toBe "replaced_after:fight"
		expect(report.unsafeSince):toBe "fight"
	end)

	it("stops and skips the rest when recovery stops, throws, answers unknown or is absent", function()
		local recoveries: { ((string, string) -> (string, string?))? } = {
			function(): (string, string?)
				return "stop", "no replacement"
			end,
			function(): (string, string?)
				error("recover exploded", 0)
			end,
			function(): (string, string?)
				return "sideways", nil
			end,
		}
		local details = { "no replacement", "recover_failed:recover exploded", "recover_unknown:sideways" }
		for index = 1, 4 do
			local runner = Core.steps.new { collect = true, recover = recoveries[index] }
			local ran = 0
			runner.step("fight", nil, function()
				error("subject lost", 0)
			end)
			runner.step("walk", nil, function()
				ran += 1
			end)
			local report = runner.report()
			expect(ran):toBe(0)
			expect(report.rows[1].recovery):toBe "stop"
			expect(report.rows[1].recoveryDetail):toBe(details[index])
			expect(report.rows[2].status):toBe "skipped"
			expect(report.rows[2].blockedBy):toBe "stopped:fight"
			expect(report.stoppedAt):toBe "fight"
		end
	end)

	it("passes failures through the traceback and clips long messages", function()
		local runner = Core.steps.new {
			collect = true,
			recover = continued,
			traceback = function(message: unknown): string
				return "traced:" .. tostring(message) .. string.rep("x", 1000)
			end,
		}
		runner.step("long", nil, function()
			error("boom", 0)
		end)
		local row = runner.report().rows[1]
		expect(string.sub(row.error or "", 1, 11)):toBe "traced:boom"
		expect(#(row.error or "")):toBe(600)
	end)

	it("returns reports that later steps and edits cannot change", function()
		local runner = Core.steps.new { collect = true, recover = continued }
		runner.step("first", nil, function() end)
		local report = runner.report()
		report.rows[1].status = "failed"
		runner.step("second", nil, function() end)
		expect(#report.rows):toBe(1)
		expect(runner.report().rows[1].status):toBe "passed"
	end)

	it("refuses a repeated step name in both modes", function()
		for _, collect in { true, false } do
			local runner = Core.steps.new { collect = collect }
			runner.step("a", nil, function() end)
			expect(pcall(runner.step, "a", nil, function() end)):toBe(false)
		end
	end)

	it("chooses the recovery from the subject after a failure", function()
		local base = { deadlineExceeded = false, subjectAlive = true, sameSubject = true, replaced = false }
		expect(Core.steps.recovery(base)):toBe "continued"
		local lost = table.clone(base)
		lost.subjectAlive, lost.sameSubject = false, false
		expect(Core.steps.recovery(lost)):toBe "stop"
		lost.replaced = true
		expect(Core.steps.recovery(lost)):toBe "replaced"
		local late = table.clone(lost)
		late.deadlineExceeded = true
		expect(Core.steps.recovery(late)):toBe "stop"
	end)
end)

return nil
