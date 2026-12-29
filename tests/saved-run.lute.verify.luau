--!strict

local Test = require "./harness"
local Brief = require "./brief"
local throws = Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Lute = require "../src/lute"
local Place = require "../src/scenario"
local Recorded = require "./recorded-scenario"
local Scenario = require "../src/lute/studio-scenario"
local Scripted = require "./scripted-studio"
local temporary = require "./temporary"

local ENTRY, DONE = Scripted.held "entry", Scripted.DONE

local function judging(ok: boolean?, fast: boolean?): (Checkpoints.Outcome, string) -> Scenario.Judgment
	return function()
		return {
			ok = ok,
			rows = if fast == nil then nil else { { name = "walks_fast", ok = fast } },
			measurements = Place.metrics.reduceAll { gap = { 1, 3 } },
		}
	end
end

describe("saved runs", function()
	it("reads the checks, measurements and case of a run that can be judged", function(_, context)
		local config, root = Recorded.prepared(context, "verify-saved-run")
		config.checks = Place.checks.define { reported = { "walks_fast" } }
		config.device = "desktop"
		config.case = { hour = 13 }
		config.judge = judging(nil, false)
		local receipt = Scenario.record(config)
		expect({ receipt.ok, receipt.status }):toEqual { false, "done" }
		expect(Place.runRecord.refusal(receipt)):toBe(nil)
		expect(Place.runRecord.passed(receipt)):toBe(false)
		local saved = Lute.scenario.readRun(receipt.path)
		expect({ saved.path, saved.runId, saved.scenarioId, saved.case }):toEqual {
			receipt.path,
			config.runId,
			"visit",
			{ hour = "13" },
		}
		expect(saved.viewport):toBe(nil)
		expect(saved.commit):toBe "abc"
		expect(saved.tree):toBe "def"
		expect(#saved.checkpoints):toBe(1)
		expect(saved.checkpoints[1].name):toBe "entry"
		local image = saved.checkpoints[1].image
		expect(image ~= nil and image.reference ~= ""):toBe(true)
		expect(saved.missingImages):toEqual {}
		expect(saved.unobserved):toEqual {}
		expect(saved.evidence):toBe(root .. "/" .. config.runId .. "/evidence.json")
		expect(saved.run.checks):toEqual { { name = "walks_fast", ok = false, detail = "failed without a detail" } }
		expect(saved.run.measurements.gap.mean):toBe(2)
	end)

	it("refuses every receipt that is no evidence, from its file and in memory", function(_, context)
		local root = temporary(context, "verify-saved-refusal")
		local count = 0
		local function refused(
			refusal: string,
			states: { string },
			judge: (Checkpoints.Outcome, string) -> Scenario.Judgment,
			change: ((Scripted.Fake, Scenario.RecordOptions) -> ())?
		)
			count += 1
			local studio = Scripted.fake(root, states)
			local config = Recorded.settings(studio, root)
			config.runId = "run-" .. count
			config.checks = Place.checks.define { reported = { "walks_fast" } }
			config.judge = judge
			if change ~= nil then
				change(studio, config)
			end
			local receipt = Scenario.record(config)
			expect(receipt.ok):toBe(false)
			expect(tostring(Place.runRecord.refusal(receipt))):toContain(refusal)
			throws(refusal, Lute.scenario.readRun, receipt.path)
		end
		local unfinished = "the drive ended timed_out: the scenario did not finish before its deadline"
		refused(unfinished, { ENTRY, Scripted.IDLE }, judging(nil, false))
		refused(
			"the drive ended faulted: arm: syntax error (answered)",
			{ ENTRY, DONE },
			judging(nil, false),
			function(studio, config)
				studio.errors.arm = "syntax error"
				Recorded.driving(config, function(drive)
					drive.arm = "arm"
				end)
			end
		)
		refused("nothing reported walks_fast", { ENTRY, DONE }, judging())
		for _, fast in { true, false } do
			refused("the run is no evidence: no frame was saved for entry", { DONE }, judging(nil, fast))
		end
		refused("the run is no evidence: the judge rejected the run", { ENTRY, DONE }, judging(false, false))
	end)

	it("refuses a run that stopped, failed outside its checks or contradicts them", function(_, context)
		local root = temporary(context, "verify-saved-shape")
		local function refused(fields: { [string]: unknown }, reason: string)
			local path = root .. "/run.json"
			fs.writeStringToFile(path, Lute.encode(fields))
			throws(reason, Lute.scenario.readRun, path)
		end
		local slow = { { name = "walks_fast", ok = false, detail = "" } }
		refused({ status = "faulted", stage = "attach", detail = "no Studio" }, "the run stopped at attach: no Studio")
		refused({ status = "done", ok = false, detail = "late" }, "the run failed outside its checks: late")
		refused(
			{ status = "done", ok = true, checks = slow },
			"the run passed although these checks failed: walks_fast"
		)
		refused({ ok = true }, "the drive ended without a status")
	end)
end)

return nil
