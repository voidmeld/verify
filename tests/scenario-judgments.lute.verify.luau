--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local temporary = require "./temporary"
local Recorded = require "./recorded-scenario"
local Scripted = require "./scripted-studio"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Core = require "../src/core"
local Lute = require "../src/lute"
local Scenario = require "../src/lute/studio-scenario"
local Place = require "../src/scenario"
local Wire = require "../src/lute/wire"

local DONE, held, passed = Scripted.DONE, Scripted.held, Scripted.passed
local settings, readRun, refusedRun, driving =
	Recorded.settings, Recorded.readRun, Recorded.refusedRun, Recorded.driving
local recordLoosely = Recorded.recordLoosely
local RESERVED: { string } =
	{ "stage", "checks", "case", "observations", "recordings", "measurements", "unreported", "viewport", "detail" }

describe("receipts of runs that broke off", function()
	it("stops before Play when the lock changes hands during preparation", function(_, context)
		local root = temporary(context, "verify-receipt-lock-prepare")
		local self = Scripted.fake(root, { held "entry", DONE })
		local config = settings(self, root)
		config.lock = { path = root .. "/lock", owner = "worker" }
		fs.writeStringToFile(root .. "/lock", "worker")
		driving(config, function()
			fs.writeStringToFile(root .. "/lock", "other")
		end)
		local run = refusedRun(config)
		expect(run.stage):toBe "lock"
		expect(tostring(run.detail)):toContain "scenario lock is not held by the requested owner"
		expect(Scripted.at(self, "play")):toBeNil()
	end)

	it("fails a finished run whose lock changed hands during the drive, and keeps its frames", function(_, context)
		local root = temporary(context, "verify-receipt-lock-drive")
		local self = Scripted.fake(root, { held "entry", DONE })
		local config = settings(self, root)
		config.lock = { path = root .. "/lock", owner = "worker" }
		fs.writeStringToFile(root .. "/lock", "worker")
		self.respond = function(code: string): Lute.StudioExchange?
			if code == "release:entry" then
				fs.writeStringToFile(root .. "/lock", "other")
			end
			return nil
		end
		local receipt = Scenario.record(config)
		expect({ receipt.ok, receipt.outcome.status }):toEqual { false, "faulted" }
		expect(tostring(receipt.detail)):toContain "scenario lock is not held by the requested owner"
		expect(#Wire.array(readRun(receipt.path).checkpoints)):toBe(1)
	end)

	it("says that the drive raised when the caller's clock raises", function(_, context)
		local root = temporary(context, "verify-receipt-drive")
		local config = settings(Scripted.fake(root, { DONE }), root)
		driving(config, function(drive)
			drive.now = function(): number
				error("the clock stopped", 0)
			end
		end)
		local run = refusedRun(config)
		expect({ run.stage, run.detail }):toEqual { "drive", "the clock stopped" }
	end)

	it("keeps the drive data when the receipt itself cannot be finished", function(_, context)
		local root = temporary(context, "verify-receipt-unwritable")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.replies["read frames"] = '{"jumps":0}'
		local config = settings(self, root)
		driving(config, function(drive)
			drive.observers = { { name = "frames", read = "read frames" } }
		end)
		config.judge = function(_: Checkpoints.Outcome, directory: string): Scenario.Judgment
			fs.createDirectory(directory .. "/evidence.json")
			return { ok = true }
		end
		local run = refusedRun(config)
		expect({ run.ok, run.status, run.stage, run.stopped, run.reset }):toEqual {
			false,
			"faulted",
			"receipt",
			true,
			true,
		}
		expect(Wire.record(Wire.array(run.checkpoints)[1]).name):toBe "entry"
		expect(Wire.record(run.cleanup).acknowledged):toBe(true)
		local observed = Wire.record(Wire.array(run.observations)[1])
		expect(fs.readFileToString(tostring(observed.path))):toBe '{"jumps":0}'
		expect(fs.exists(root .. "/sample-1/console.txt")):toBe(true)
	end)
end)

describe("reasons that fail a receipt", function()
	local function reasonOf(
		context: Core.Context,
		name: string,
		states: { string },
		change: (Scripted.Fake, Scenario.RecordOptions) -> ()
	): string
		local root = temporary(context, "verify-reason-" .. name)
		local self = Scripted.fake(root, states)
		local config = settings(self, root)
		change(self, config)
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(false)
		expect(readRun(receipt.path).ok):toBe(false)
		expect(receipt.stage):toBeNil()
		return tostring(receipt.detail)
	end

	it("refuses a seen checkpoint without a frame, although nothing expected it", function(_, context)
		local function unexpected(drive: Checkpoints.Options)
			drive.expected = nil
		end
		expect(reasonOf(context, "missed", { passed "entry", held "exit", DONE }, function(_, config)
			driving(config, unexpected)
		end)):toBe "no frame was saved for entry; the hold at entry ended before the driver released it"
		expect(reasonOf(context, "capture", { held "entry", DONE }, function(self, config)
			self.exchanges.screen_capture = { status = "answered", result = Scripted.failure "no window" }
			driving(config, unexpected)
		end)):toBe "no frame was saved for entry"
	end)

	it("refuses an observer that was skipped", function(_, context)
		expect(reasonOf(context, "skipped", { held "entry", DONE }, function(_, config)
			driving(config, function(drive)
				drive.observers = { { name = "door", read = "read door", at = "exit" } }
			end)
		end)):toBe "observer door: checkpoint exit did not pause"
	end)

	it("refuses a scenario whose hold failed in the place", function(_, context)
		local states = { held "entry", '{"checkpoint":"entry","failure":"the hold at exit failed: no camera"}' }
		expect(reasonOf(context, "hold", states, function() end)):toBe "the scenario failed: the hold at exit failed: no camera"
	end)

	it("refuses a run whose requested result is empty", function(_, context)
		expect(reasonOf(context, "result", { held "entry", DONE }, function(self, config)
			self.replies["read result"] = ""
			driving(config, function(drive)
				drive.result = function(): string
					return "read result"
				end
			end)
		end)):toBe "the scenario published no result"
	end)

	it("refuses a run whose frame disappeared before it was sealed", function(_, context)
		expect(reasonOf(context, "seal", { held "entry", DONE }, function(_, config)
			config.judge = function(outcome: Checkpoints.Outcome): Scenario.Judgment
				fs.remove(assert(outcome.checkpoints[1].image).reference)
				return { ok = true }
			end
		end)):toContain "evidence visit / Client / entry / frame.png: "
	end)

	it("refuses a run whose attachment did not restore Studio", function(_, context)
		expect(reasonOf(context, "cleanup", { held "entry", DONE }, function(self)
			self.exchanges["stop play"] = { status = "answered", result = Scripted.failure "stop refused" }
		end)):toContain "the attachment did not close cleanly: stop refused"
	end)
end)

describe("judgments", function()
	local declared = Place.checks.define { reported = { "console_clean" } }
	local ROWS = "rows = { { name = 'console_clean', ok = true } }"

	local function judgedAs(
		context: Core.Context,
		name: string,
		judgment: string,
		checks: Place.DeclaredChecks?
	): { [string]: unknown }
		local root = temporary(context, "verify-judgment-" .. name)
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.checks = checks
		return recordLoosely(config, judgment)
	end

	it("needs no ok when checks are declared, and still accepts a rejection", function(_, context)
		expect(judgedAs(context, "quiet", "{ " .. ROWS .. " }", declared).ok):toBe(true)
		local rejected = judgedAs(context, "rejected", "{ ok = false, " .. ROWS .. " }", declared)
		expect({ rejected.ok, rejected.detail }):toEqual { false, "the judge rejected the run" }
		local silent = judgedAs(context, "silent", "{}", nil)
		expect({ silent.ok, silent.detail }):toEqual {
			false,
			"the judge returned no ok and the run declares no checks",
		}
	end)

	it("keeps the drive data and gives a reason for each malformed part", function(_, context)
		local cases = {
			{
				"rows = { 'a', { ok = true } }",
				"check reported row 1 is not a table; check reported row 2 has no name",
			},
			{ "rows = 'a'", "check the reported rows are not a list" },
			{ "fields = 'a'", "judgment fields is not a table" },
			{ "fields = { 'a' }", "judgment fields has the key 1, which is not text" },
			{ "measurements = 'a'", "judgment measurements is not a table" },
			{ "measurements = { hits = 3 }", "measurement hits is not a metric summary" },
			{ "metrics = { hits = 3 }", "judgment markdown is not text; give metric summaries as measurements" },
		}
		for index, case in cases do
			local run = judgedAs(context, "malformed-" .. index, "{ ok = true, " .. case[1] .. " }", nil)
			expect({ run.ok, run.detail, run.status, run.stage }):toEqual { false, case[2], "done" }
			expect(#Wire.array(run.checkpoints)):toBe(1)
		end
	end)

	it("writes markdown to metrics.md, and still accepts the earlier name for it", function(_, context)
		local names: { string } = { "markdown", "metrics" }
		for _, key in names do
			local run = judgedAs(context, key, "{ ok = true, " .. key .. " = '| a |' }", nil)
			expect(run.ok):toBe(true)
			local directory = string.match(tostring(run.evidence), "^(.*)/evidence%.json$")
			expect(fs.readFileToString(assert(directory) .. "/metrics.md")):toBe "| a |\n"
		end
	end)

	it("reserves every receipt field, whether this run writes it or not", function(_, context)
		for _, key in RESERVED do
			local run = judgedAs(context, "field-" .. key, "{ ok = true, fields = { " .. key .. " = 'mine' } }", nil)
			expect(run.detail):toBe("judge field " .. key .. " is already a receipt field")
		end
	end)
end)

return nil
