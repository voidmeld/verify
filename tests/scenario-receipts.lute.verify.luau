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

local DONE, held = Scripted.DONE, Scripted.held
local settings, readRun, refusedRun, driving =
	Recorded.settings, Recorded.readRun, Recorded.refusedRun, Recorded.driving

describe("receipts of runs that never started", function()
	it("leaves a started receipt, not ok, for a host that dies during the run", function(_, context)
		local root = temporary(context, "verify-receipt-started")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.device = "desktop"
		config.case = { hour = 22 }
		config.checks = Place.checks.define { reported = { "console_clean" } }
		local during: { [string]: unknown } = {}
		driving(config, function()
			during = readRun(root .. "/sample-1/run.json")
		end)
		Scenario.record(config)
		expect(during):toEqual {
			runId = "sample-1",
			scenarioId = "visit",
			viewport = "desktop",
			case = { hour = 22 },
			status = "started",
			stage = "started",
			detail = "the run has not finished",
			checks = { { name = "console_clean", ok = false, detail = "nothing reported this check" } },
			unreported = { "console_clean" },
			ok = false,
		}
		local finished = readRun(root .. "/sample-1/run.json")
		expect({ finished.status, finished.stage }):toEqual { "done" }
		expect(fs.exists(root .. "/sample-1/run.json.part")):toBe(false)
	end)

	it("writes the reason when the lock is held by another owner", function(_, context)
		local root = temporary(context, "verify-receipt-lock")
		local self = Scripted.fake(root, { DONE })
		local config = settings(self, root)
		config.lock = { path = root .. "/lock", owner = "worker" }
		config.device = "desktop"
		config.case = { hour = 22 }
		config.checks = Place.checks.define { reported = { "console_clean" } }
		fs.writeStringToFile(root .. "/lock", "other")
		local run, reason = refusedRun(config)
		expect(reason):toContain "scenario lock is not held by the requested owner"
		expect({ run.ok, run.status, run.stage, run.runId, run.scenarioId, run.viewport }):toEqual {
			false,
			"faulted",
			"lock",
			"sample-1",
			"visit",
			"desktop",
		}
		expect(tostring(run.detail)):toContain "scenario lock is not held by the requested owner"
		expect(run.case):toEqual { hour = 22 }
		expect(run.unreported):toEqual { "console_clean" }
		expect(#self.events):toBe(0)
	end)

	it("writes the reason when the attachment is refused", function(_, context)
		local root = temporary(context, "verify-receipt-attach")
		local config = settings(Scripted.fake(root, { DONE }), root)
		config.attach.studioId = "studio-b"
		local run = refusedRun(config)
		expect(run.stage):toBe "attach"
		expect(tostring(run.detail)):toContain "no open Studio matches"
	end)

	it("names both places when the open place is another one", function(_, context)
		local root = temporary(context, "verify-receipt-place")
		local config = settings(Scripted.fake(root, { DONE }), root)
		config.place = { placeId = "13", localFile = "gallery.rbxl" }
		local run = refusedRun(config)
		expect(run.stage):toBe "attach"
		expect(run.detail):toBe "scenario place mismatch: wanted place 13 or local file gallery.rbxl, found place 12 named ok"
	end)

	it("writes the reason when preparation or the build check raises", function(_, context)
		local root = temporary(context, "verify-receipt-prepare")
		local config = settings(Scripted.fake(root, { DONE }), root)
		config.prepare = function(): (Checkpoints.Options, Core.EvidenceBuild)
			error("the build is stale", 0)
		end
		local run = refusedRun(config)
		expect({ run.stage, run.detail, run.ok }):toEqual { "prepare", "the build is stale", false }
	end)

	it("refuses undeclared checks before it reserves a directory", function(_, context)
		local root = temporary(context, "verify-receipt-undeclared")
		local config = settings(Scripted.fake(root, { DONE }), root)
		Lute.chunk.load("config.checks = { reported = { 'console_clean' } }", { environment = { config = config } })()
		local ok, reason: unknown = pcall(Scenario.record, config)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "scenario checks needs the result of Scenario.checks.define"
		expect(fs.exists(root .. "/sample-1")):toBe(false)
	end)

	it("refuses to record from Play before it reserves a directory", function(_, context)
		local root = temporary(context, "verify-receipt-play")
		local self = Scripted.fake(root, { held "entry", DONE })
		local config = settings(self, root)
		config.attach.mode = "play"
		local ok, reason: unknown = pcall(Scenario.record, config)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "recorded scenarios start in Edit"
		expect(#self.events):toBe(0)
		expect(fs.exists(root .. "/sample-1")):toBe(false)
	end)

	it("attaches a second time when the first listing got no answer, and no third time", function(_, context)
		local root = temporary(context, "verify-receipt-second-attach")
		local function listing(silent: number, runId: string): (Scenario.RecordOptions, () -> number)
			local self = Scripted.fake(root, { held "entry", DONE })
			local config = settings(self, root)
			config.runId = runId
			local lists = 0
			local base = self.transport.call
			config.attach.transport = {
				close = self.transport.close,
				call = function(tool: string, arguments: string, deadline: number): Lute.StudioExchange
					if tool == "list_roblox_studios" then
						lists += 1
						if lists <= silent then
							return { status = "unanswered", detail = "no answer yet" }
						end
					end
					return base(tool, arguments, deadline)
				end,
			}
			return config, function(): number
				return lists
			end
		end
		local once, asked = listing(1, "second")
		expect(Scenario.record(once).ok):toBe(true)
		expect(asked()):toBe(2)
		local never, tried = listing(math.huge, "third")
		local run, reason = refusedRun(never)
		expect(run.stage):toBe "attach"
		expect(reason):toContain "possibly_sent: "
		expect(tried()):toBe(2)
	end)

	it("refuses to reuse a run id and leaves the earlier receipt alone", function(_, context)
		local root = temporary(context, "verify-receipt-reuse")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(true)
		local ok, reason: unknown = pcall(Scenario.record, config)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "use a run id without a directory"
		expect(readRun(receipt.path).ok):toBe(true)
	end)
end)

describe("declared checks in a receipt", function()
	local declared = Place.checks.define {
		limits = { target_defeated = { hits = { min = 1 } } },
		reported = { "console_clean" },
	}

	it("records the rows, the measurements and the observations of a passing run", function(_, context)
		local root = temporary(context, "verify-checks-pass")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.replies["read frames"] = '{"jumps":0}'
		local config = settings(self, root)
		config.checks = declared
		local base = config.prepare
		config.prepare = function(session, directory)
			local drive, build = base(session, directory)
			drive.observers = { { name = "plate frames", install = "watch", read = "read frames" } }
			return drive, build
		end
		config.judge = function(): Scenario.Judgment
			return {
				ok = true,
				measurements = Place.metrics.reduceAll { hits = { 2, 1 } },
				rows = { { name = "console_clean", ok = true, detail = "0 errors" } },
			}
		end
		local receipt = Scenario.record(config)
		expect(receipt.detail):toBe(nil)
		expect(receipt.ok):toBe(true)
		local run = readRun(receipt.path)
		expect(run.checks):toEqual {
			{ name = "console_clean", ok = true, detail = "0 errors" },
			{ name = "target_defeated", ok = true, detail = "" },
		}
		expect(run.unreported):toEqual {}
		expect(Wire.record(run.measurements).hits):toEqual { count = 2, mean = 1.5, p90 = 2, max = 2, over = 0, min = 1 }
		local observed = Wire.record(Wire.array(run.observations)[1])
		expect({ observed.name, observed.status, observed.context }):toEqual { "plate frames", "read", "Client" }
		expect(observed.text):toBe(nil)
		expect(fs.readFileToString(tostring(observed.path))):toBe '{"jumps":0}'
		expect(fs.readFileToString(root .. "/sample-1/metrics.md")):toContain "| visit | hits | 2 |"
		local report = Wire.decode(fs.readFileToString(root .. "/sample-1/evidence.json"))
		local names: { string } = {}
		for _, artifact in report.results[1].artifacts do
			table.insert(names, artifact.name)
		end
		expect(table.find(names, "observation-plate_frames.txt") ~= nil):toBe(true)
	end)

	it("fails a run whose judge says nothing about a declared check", function(_, context)
		local root = temporary(context, "verify-checks-silent")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.checks = declared
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(false)
		expect(receipt.outcome.status):toBe "done"
		expect(tostring(receipt.detail)):toContain "check console_clean: nothing reported this check"
		expect(tostring(receipt.detail)):toContain "check target_defeated: nothing reported this check"
		expect(readRun(receipt.path).unreported):toEqual { "console_clean", "target_defeated" }
	end)

	it("reports every declared check when the judge raises", function(_, context)
		local root = temporary(context, "verify-checks-raise")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.checks = declared
		config.judge = function(): Scenario.Judgment
			error("no result", 0)
		end
		local run = readRun(Scenario.record(config).path)
		expect({ run.ok, run.judgeError }):toEqual { false, "no result" }
		expect(#Wire.array(run.checks)):toBe(2)
	end)

	it("fails a reported row without a declaration and a malformed measurement", function(_, context)
		local root = temporary(context, "verify-checks-row")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.judge = function(): Scenario.Judgment
			return {
				ok = true,
				measurements = { hits = { count = 1 } },
				rows = { { name = "door_opens", ok = false, detail = "still shut" } },
			}
		end
		local receipt = Scenario.record(config)
		expect(receipt.checks):toEqual { { name = "door_opens", ok = false, detail = "still shut" } }
		expect(receipt.detail):toBe "measurement hits is not a metric summary; check door_opens: still shut"
	end)

	it("fails a run with a failed observer or a hold that timed out", function(_, context)
		local root = temporary(context, "verify-checks-observer")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.errors["read frames"] = "monitor is gone"
		self.replies["release:entry"] = "late|entry"
		local config = settings(self, root)
		local base = config.prepare
		config.prepare = function(session, directory)
			local drive, build = base(session, directory)
			local frames: Checkpoints.Observer = { name = "frames", read = "read frames" }
			drive.observers = table.freeze { table.freeze(frames) }
			return drive, build
		end
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(false)
		expect(receipt.detail):toBe "the hold at entry ended before the driver released it; observer frames: read: monitor is gone (answered)"
	end)

	it("fails a run that missed a hold which nobody listed as expected", function(_, context)
		local root = temporary(context, "verify-checks-missed-hold")
		local states = { '{"checkpoint":"exit","held":true,"holds":["entry","exit"]}', DONE }
		local config = settings(Scripted.fake(root, states), root)
		driving(config, function(drive)
			drive.expected = nil
		end)
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(false)
		expect(receipt.detail):toBe "no frame was saved for entry; the hold at entry ended before the driver released it"
		expect(receipt.unusable):toEqual {
			"no frame was saved for entry",
			"the hold at entry ended before the driver released it",
		}
		expect(readRun(receipt.path).unusable):toEqual(receipt.unusable)
	end)

	it("fails a run whose Play or reset did not finish, or that recorded no clip", function(_, context)
		local root = temporary(context, "verify-checks-unfinished")
		local function unusable(runId: string, change: (Scripted.Fake, Scenario.RecordOptions) -> ()): { string }
			local self = Scripted.fake(root, { held "entry", DONE })
			local config = settings(self, root)
			config.runId = runId
			driving(config, function(drive)
				drive.reset = "reset"
			end)
			change(self, config)
			local receipt = Scenario.record(config)
			expect(receipt.ok):toBe(false)
			expect(readRun(receipt.path).ok):toBe(false)
			return assert(receipt.unusable)
		end
		local playing = unusable("playing", function(self)
			self.exchanges["stop play"] = { status = "answered", result = Scripted.failure "stuck" }
		end)
		expect(table.find(playing, "Play did not stop") ~= nil):toBe(true)
		expect(unusable("unreset", function(self)
			self.errors.reset = "no save"
		end)):toEqual { "reset: no save (answered)", "the reset did not finish" }
		expect(unusable("unrecorded", function(_, config)
			config.requireClips = true
		end)):toEqual { "no clip was requested" }
	end)

	it("fails a run whose evidence report did not pass", function(_, context)
		local root = temporary(context, "verify-checks-evidence")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.judge = function(outcome): Scenario.Judgment
			table.insert(outcome.checkpoints, outcome.checkpoints[1])
			return { ok = true }
		end
		local receipt = Scenario.record(config)
		expect({ receipt.ok, receipt.detail }):toEqual { false, "the evidence report did not pass" }
		expect(readRun(receipt.path).ok):toBe(false)
	end)

	it("keeps the receipt when a judge field repeats a receipt field or cannot be written", function(_, context)
		local root = temporary(context, "verify-checks-fields")
		local config = settings(Scripted.fake(root, { held "entry", DONE }), root)
		config.judge = function(): Scenario.Judgment
			return { ok = true, fields = { status = "mine", ratio = math.nan, note = "kept" } }
		end
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(false)
		expect(tostring(receipt.detail)):toContain "judge field status is already a receipt field"
		expect(tostring(receipt.detail)):toContain "judge field ratio cannot be written"
		local run = readRun(receipt.path)
		expect({ run.status, run.note, run.ok }):toEqual { "done", "kept", false }
	end)
end)

describe("sweeps over several axes", function()
	local Viewport = Scenario.viewport
	local desktop, phone = Viewport.profile "desktop", Viewport.profile "phone_portrait"

	local function sweepOptions(self: Scripted.Fake, root: string, axes: { Scenario.Axis }?): Scenario.SweepOptions
		local base = settings(self, root)
		for _, view in { desktop, phone } do
			self.replies[Viewport.source(view)] = Viewport.marker(view)
			self.replies[Viewport.scaling(view)] = "viewport-scaling:FitToWindow"
			self.replies[Viewport.reset(view, "FitToWindow")] = "viewport-reset"
		end
		return {
			attach = base.attach,
			place = base.place,
			root = root,
			scenarioId = "visit",
			viewports = { desktop, phone },
			axes = axes,
			runId = function(_, case)
				return "visit-" .. case.name
			end,
			prepare = function(session, directory, _, case)
				local drive, build = base.prepare(session, directory)
				drive.arm = "arm hour " .. tostring(case.values.hour)
				return drive, build
			end,
			judge = function(_, _, _, case)
				return {
					ok = case.values.hour ~= 22 or case.values.guest ~= "child",
					fields = { hour = case.values.hour },
				}
			end,
		}
	end

	it("records every combination once, viewport first, and labels each receipt", function(_, context)
		local root = temporary(context, "verify-axes")
		local states: { string } = {}
		for _ = 1, 8 do
			table.insert(states, held "entry")
			table.insert(states, DONE)
		end
		local self = Scripted.fake(root, states)
		local swept = Scenario.sweep(sweepOptions(self, root, {
			{ name = "hour", values = { 13, 22 } },
			{ name = "guest", values = { "adult", "child" } },
		}))
		local names: { string } = {}
		for _, entry in swept.entries do
			table.insert(names, entry.case.name)
			local run = readRun(assert(entry.receipt).path)
			expect(run.case):toEqual(entry.case.values)
			expect(run.viewport):toBe(entry.viewport)
			expect(run.hour):toBe(entry.case.values.hour)
		end
		expect(names):toEqual {
			"desktop-hour_13-guest_adult",
			"desktop-hour_13-guest_child",
			"desktop-hour_22-guest_adult",
			"desktop-hour_22-guest_child",
			"phone_portrait-hour_13-guest_adult",
			"phone_portrait-hour_13-guest_child",
			"phone_portrait-hour_22-guest_adult",
			"phone_portrait-hour_22-guest_child",
		}
		expect(swept.ok):toBe(false)
		expect(swept.failed):toEqual { "desktop-hour_22-guest_child", "phone_portrait-hour_22-guest_child" }
		expect(swept.entries[4].detail):toBe "the judge rejected the run"
		expect(Scripted.at(self, "arm hour 13") ~= nil and Scripted.at(self, "arm hour 22") ~= nil):toBe(true)
	end)

	it("asks for the declared checks of each case and keeps a receipt for a refused one", function(_, context)
		local root = temporary(context, "verify-axes-checks")
		local config = sweepOptions(
			Scripted.fake(root, { held "entry", DONE, held "entry", DONE }),
			root,
			{ { name = "hour", values = { 13, 22 } } }
		)
		config.viewports = { desktop }
		config.checks = function(_, case)
			return Place.checks.define {
				reported = if case.values.hour == 22 then { "lamps_lit", "route_readable" } else { "route_readable" },
			}
		end
		config.judge = function(): Scenario.Judgment
			return { ok = true, rows = { { name = "route_readable", ok = true } } }
		end
		local swept = Scenario.sweep(config)
		expect(swept.failed):toEqual { "desktop-hour_22" }
		expect(swept.entries[2].detail):toBe "check lamps_lit: nothing reported this check"

		local locked = sweepOptions(Scripted.fake(root, { DONE }), root, nil)
		locked.viewports = { desktop }
		locked.lock = { path = root .. "/lock", owner = "worker" }
		fs.writeStringToFile(root .. "/lock", "other")
		local refused = Scenario.sweep(locked)
		expect(assert(refused.entries[1].receipt).stage):toBe "lock"
		expect(refused.failed):toEqual { "desktop" }
		expect(refused.entries[1].case):toEqual { name = "desktop", viewport = desktop, values = {} }
		expect(readRun(assert(refused.entries[1].receipt).path).stage):toBe "lock"
		expect(readRun(assert(refused.entries[1].receipt).path).case):toBe(nil)
	end)

	it("refuses a case without declared checks before it attaches", function(_, context)
		local root = temporary(context, "verify-axes-undeclared")
		local self = Scripted.fake(root, { DONE })
		local config = sweepOptions(self, root, { { name = "hour", values = { 13, 22 } } })
		config.runId = function(_, case)
			return "undeclared-" .. case.name
		end
		Lute.chunk.load(
			"config.checks = function(_, case) if case.values.hour == 13 then return declared end end",
			{ environment = { config = config, declared = Place.checks.define { reported = { "route_readable" } } } }
		)()
		local ok, reason: unknown = pcall(Scenario.sweep, config)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "the sweep case desktop-hour_22 needs the result of Scenario.checks.define"
		expect(#self.events):toBe(0)
		expect(fs.exists(root .. "/undeclared-desktop-hour_13")):toBe(false)
	end)

	it("refuses an empty axis, a repeated value and a repeated axis before it attaches", function(_, context)
		local root = temporary(context, "verify-axes-invalid")
		local self = Scripted.fake(root, { DONE })
		local function refusal(axes: { Scenario.Axis }): string
			local ok, reason: unknown = pcall(Scenario.sweep, sweepOptions(self, root, axes))
			expect(ok):toBe(false)
			return tostring(reason)
		end
		expect(refusal { { name = "hour", values = {} } }):toContain "sweep axis hour needs at least one value"
		expect(refusal { { name = "hour", values = { 13, 13 } } }):toContain "sweep axis hour repeats the value 13"
		expect(refusal { { name = "hour", values = { 1 } }, { name = "hour", values = { 2 } } }):toContain "distinct names"
		expect(#self.events):toBe(0)
	end)
end)

return nil
