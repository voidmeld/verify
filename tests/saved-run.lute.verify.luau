--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Lute = require "../src/lute"
local Place = require "../src/scenario"
local Recorded = require "./recorded-scenario"
local Scenario = require "../src/lute/studio-scenario"
local Scripted = require "./scripted-studio"
local temporary = require "./temporary"

local FINISHED = table.freeze { Scripted.held "entry", Scripted.DONE }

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
		local root = temporary(context, "verify-saved-run")
		local config = Recorded.settings(Scripted.fake(root, table.clone(FINISHED)), root)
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
		local cases: {
			{
				states: { string },
				judge: (Checkpoints.Outcome, string) -> Scenario.Judgment,
				change: ((Scripted.Fake, Scenario.RecordOptions) -> ())?,
				refusal: string,
			}
		} =
			{
				{
					states = { Scripted.held "entry", Scripted.IDLE },
					judge = judging(nil, false),
					refusal = "the drive ended timed_out: the scenario did not finish before its deadline",
				},
				{
					states = table.clone(FINISHED),
					judge = judging(nil, false),
					change = function(studio, config)
						studio.errors.arm = "syntax error"
						Recorded.driving(config, function(drive)
							drive.arm = "arm"
						end)
					end,
					refusal = "the drive ended faulted: arm: syntax error (answered)",
				},
				{ states = table.clone(FINISHED), judge = judging(), refusal = "nothing reported walks_fast" },
				{
					states = { Scripted.DONE },
					judge = judging(nil, true),
					refusal = "the run is no evidence: no frame was saved for entry",
				},
				{
					states = { Scripted.DONE },
					judge = judging(nil, false),
					refusal = "the run is no evidence: no frame was saved for entry",
				},
				{
					states = table.clone(FINISHED),
					judge = judging(false, false),
					refusal = "the run is no evidence: the judge rejected the run",
				},
			}
		for index, case in cases do
			local studio = Scripted.fake(root, case.states)
			local config = Recorded.settings(studio, root)
			config.runId = "run-" .. index
			config.checks = Place.checks.define { reported = { "walks_fast" } }
			config.judge = case.judge
			if case.change ~= nil then
				case.change(studio, config)
			end
			local receipt = Scenario.record(config)
			expect(receipt.ok):toBe(false)
			expect(tostring(Place.runRecord.refusal(receipt))):toContain(case.refusal)
			expect(function()
				Lute.scenario.readRun(receipt.path)
			end):toThrow(case.refusal)
		end
	end)

	it("refuses a run that stopped, failed outside its checks or contradicts them", function(_, context)
		local root = temporary(context, "verify-saved-shape")
		local function refused(fields: { [string]: unknown }, reason: string)
			local path = root .. "/run.json"
			fs.writeStringToFile(path, Lute.encode(fields))
			expect(function()
				Lute.scenario.readRun(path)
			end):toThrow(reason)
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
