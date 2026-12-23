--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local virtualTime = require "./virtual-time"

local fs = require "@std/fs"
local process = require "@std/process"
local system = require "@std/system"

local Verify = require "../src/core"
local Gate = require "../src/gate"
local Lute = require "../src/lute"
local Files = require "../src/lute/files"
local GateRuntime = require "../src/lute/gate"
local LuteRuntime = require "../src/lute/runtime"

local ROOT = ".lute/tmp/verify-gate-test"
local WINDOWS = system.win32
local NEWLINE = if WINDOWS then "\r\n" else "\n"

local CMD: { [string]: string } = {
	["echo fine"] = "echo fine",
	["echo ok"] = "echo ok",
	["echo never"] = "echo never",
	["true"] = "exit 0",
	["false"] = "exit 1",
	["exit 3"] = "exit 3",
	["sleep 1"] = "ping -n 2 127.0.0.1 >nul",
	["sleep 600"] = "ping -n 601 127.0.0.1 >nul",
	["sleep 600; echo late"] = "ping -n 601 127.0.0.1 >nul&echo late",
	["echo to-out; echo to-err >&2; exit 4"] = "echo to-out&(echo to-err)1>&2&exit 4",
	['printf "not json" > "$1"'] = "exit 2",
	['test "$GATE_PROBE" = yes'] = "if %GATE_PROBE%==yes (exit 0) else (exit 1)",
	['test "$GATE_PROBE" = yes && test -n "$HOME" && test "$(basename "$(pwd)")" = cwd'] = "if %GATE_PROBE%==yes (if defined SystemRoot (cd | findstr /e cwd) else (exit 1)) else (exit 1)",
}

type ShOptions = { deadlineSeconds: number?, report: Gate.ReportExpectation? }
type Extras = {
	isolate: boolean?,
	workers: number?,
	sourceDeadlineSeconds: number?,
	deadlineSeconds: number?,
	tier: string?,
}

local function sh(id: string, script: string, extra: ShOptions?): Gate.ProducerDraft
	local more: ShOptions = extra or {}
	local argv = if WINDOWS
		then { "cmd", "/c", assert(CMD[script], "no Windows command for " .. script) }
		else { "/bin/sh", "-c", script, "sh" }
	return { id = id, kind = "command", argv = argv, deadlineSeconds = more.deadlineSeconds, report = more.report }
end

local function copy(source: string): { string }
	return if WINDOWS
		then { tostring(process.execPath()), "run", "tests/programs/copy.luau", source, "{report}" }
		else { "/bin/cp", source, "{report}" }
end

local function recordOf(outcome: Gate.Outcome, id: string): Gate.Record
	for _, record in outcome.producers do
		if record.id == id then
			return record
		end
	end
	error("no record for " .. id)
end

local function reportOf(name: string, source: string?): Verify.Report
	local clock = 0
	local harness = Verify.createHarness {
		now = function()
			clock += 0.001
			return clock
		end,
		source = source,
		prefixIds = false,
	}
	harness:case(name, function(context)
		context:expect(1):toBe(1)
	end)
	return harness:run { executor = "child" }
end

local function runIn(
	label: string,
	producers: { Gate.ProducerDraft },
	policy: Gate.PolicyDraft?,
	runId: string?
): Gate.Outcome
	return Lute.gate.run(
		Gate.define { id = label, producers = producers, policy = policy },
		{ directory = ROOT, runId = runId or label }
	)
end

local function fixture(name: string, source: string): string
	Files.ensureDirectory(ROOT .. "/modules")
	local path = `{ROOT}/modules/{name}.verify.luau`
	fs.writeStringToFile(path, source)
	return path
end

local function specs(locators: { string }, extra: Extras?): Gate.ProducerDraft
	local more: Extras = extra or {}
	return {
		id = "specs",
		kind = "tests",
		worker = "examples/worker.luau",
		locators = locators,
		deadlineSeconds = more.deadlineSeconds or 600,
		isolate = more.isolate,
		workers = more.workers,
		sourceDeadlineSeconds = more.sourceDeadlineSeconds,
		tier = more.tier,
	}
end

describe("shared gate process slots", function()
	local function exercise(
		limit: number,
		commandFailure: boolean?,
		testDeadline: number?
	): (Gate.Outcome, number, number, number)
		local active, peak, workers, workerPeak, overlapPeak, commandActive = 0, 0, 0, 0, 0, false
		local runtime = table.clone(LuteRuntime)
		runtime.bounded, runtime.time, runtime.process =
			{ mechanism = "job" }, virtualTime(), table.clone(LuteRuntime.process)
		runtime.process.run = function(argv: { string }): LuteRuntime.ProcessResult
			local worker = table.find(argv, "examples/worker.luau")
			active += 1
			peak = math.max(peak, active)
			if worker then
				workers += 1
				workerPeak = math.max(workerPeak, workers)
				if commandActive then
					overlapPeak = math.max(overlapPeak, workers)
				end
				runtime.time.wait(0.15)
				local unit = Lute.decodeBatch(fs.readFileToString(argv[worker + 1])).units[1]
				fs.writeStringToFile(argv[worker + 2], Lute.encode(reportOf(unit.locator .. "::pass", unit.locator)))
				workers -= 1
			else
				commandActive = true
				runtime.time.wait(0.05)
				commandActive = false
			end
			active -= 1
			if worker == nil and commandFailure then
				error("process start failed", 0)
			end
			return { ok = true, exitcode = 0, stdout = "", stderr = "" }
		end
		local outcome = GateRuntime.create(runtime).run(
			Gate.define {
				id = "process-slots",
				producers = {
					{ id = "command", kind = "command", argv = { "probe-command" }, exclusive = false },
					{
						id = "specs",
						kind = "tests",
						worker = "examples/worker.luau",
						exclusive = false,
						locators = { "one", "two", "three", "four", "five", "six" },
						isolate = true,
						workers = 4,
						deadlineSeconds = testDeadline or 5,
					},
				},
				policy = { concurrency = 2 },
			},
			{ directory = ROOT, runId = "process-slots", processLimit = limit }
		)
		return outcome, peak, workerPeak, overlapPeak
	end

	it("shares slots, releases on start failure, respects deadlines and rejects invalid limits", function()
		local ok, peak, wPeak, oPeak = exercise(4)
		assert(
			ok.acceptance.verdict == "release"
				and Gate.testCases(ok).passed == 7
				and peak == 4
				and oPeak == 3
				and wPeak == 4
		)

		local failed, fPeak = exercise(1, true)
		assert(
			recordOf(failed, "command").status == "failed"
				and recordOf(failed, "specs").status == "passed"
				and fPeak == 1
		)

		local timed, tPeak, twPeak = exercise(1, false, 0.02)
		assert(recordOf(timed, "command").status == "passed" and recordOf(timed, "specs").status == "failed")
		assert(Gate.testCases(timed).timedOut == 6 and tPeak == 1 and twPeak == 0)

		for _, limit in { 0, -1, 1.5, math.huge, math.nan } do
			expect(function()
				exercise(limit)
			end):toThrow "processLimit must be a positive integer"
		end
	end)
end)

describe("gate commands and run-bound reports on the Lute host", function()
	it("captures exit codes, logs, signals, deadlines, concurrency, env/cwd and dependency order", function()
		local codes =
			runIn("exit-codes", { sh("good", "echo fine"), sh("bad", "echo to-out; echo to-err >&2; exit 4") })
		local bad = recordOf(codes, "bad")
		assert(recordOf(codes, "good").status == "passed" and bad.status == "failed" and bad.exitcode == 4)
		assert(
			bad.log ~= nil
				and bad.log.stderr == "to-err" .. NEWLINE
				and codes.acceptance.verdict == "failed"
				and codes.execution.report.total == 2
		)
		local text = fs.readFileToString(assert(bad.log.reference))
		expect(text):toContain "to-out"
		expect(text):toContain "exit 4"

		if not WINDOWS then
			local killed = runIn(
				"killed",
				{ sh("self", "kill -KILL $$"), sh("watchdog", "kill -KILL $PPID", { deadlineSeconds = 2 }) }
			)
			for _, id in { "self", "watchdog" } do
				local rec = recordOf(killed, id)
				assert(rec.status == "failed" and rec.exitcode == 137)
			end
			expect(killed.acceptance.verdict):toEqual "failed"
		end

		local hung = runIn("deadline", { sh("hung", "sleep 600; echo late", { deadlineSeconds = 1 }) })
		local hRec = recordOf(hung, "hung")
		assert(
			hRec.status == "timed_out"
				and hRec.timedOut
				and assert(hRec.log).stdout == ""
				and not hung.acceptance.releasable
		)

		local dir = ROOT .. "/meet"
		if fs.exists(dir) then
			fs.removeDirectory(dir, { recursive = true })
		end
		Files.ensureDirectory(dir)
		local function guest(id: string): Gate.ProducerDraft
			return {
				id = id,
				kind = "command",
				argv = { tostring(process.execPath()), "run", "tests/programs/meet.luau", dir, id, "2" },
			}
		end
		expect(runIn("overlap", { guest "a", guest "b" }, { concurrency = 2 }).acceptance.verdict):toEqual "release"

		local runtime = table.clone(LuteRuntime)
		runtime.bounded, runtime.time, runtime.process =
			{ mechanism = "job" }, virtualTime(), table.clone(LuteRuntime.process)
		local active, peak = 0, 0
		runtime.process.run = function(): LuteRuntime.ProcessResult
			active += 1
			peak = math.max(peak, active)
			runtime.time.wait(1)
			active -= 1
			return { ok = true, exitcode = 0, stdout = "", stderr = "" }
		end
		local limited = GateRuntime.create(runtime).run(
			Gate.define {
				id = "concurrent",
				producers = { sh("a", "sleep 1"), sh("b", "sleep 1"), sh("c", "sleep 1") },
				policy = { concurrency = 2 },
			},
			{ directory = ROOT, runId = "concurrent" }
		)
		assert(
			limited.acceptance.verdict == "release"
				and peak == 2
				and runtime.time.clock() >= 2
				and runtime.time.clock() < 3
		)

		local dl = runIn(
			"run-deadline",
			{ sh("first", "sleep 600"), sh("second", "echo never") },
			{ deadlineSeconds = 1 }
		)
		assert(
			recordOf(dl, "first").status == "timed_out"
				and recordOf(dl, "second").status == "timed_out"
				and dl.acceptance.verdict == "failed"
		)
		expect(recordOf(dl, "second").detail):toContain "run deadline"

		Files.ensureDirectory(ROOT .. "/cwd")
		local probe = sh("probe", 'test "$GATE_PROBE" = yes && test -n "$HOME" && test "$(basename "$(pwd)")" = cwd')
		probe.env, probe.cwd = { GATE_PROBE = "yes" }, ROOT .. "/cwd"
		local ctx = runIn("context", { probe, sh("wrong", 'test "$GATE_PROBE" = yes') })
		assert(recordOf(ctx, "probe").status == "passed" and recordOf(ctx, "wrong").status == "failed")

		local marker = ROOT .. "/order.txt"
		Files.ensureDirectory(ROOT)
		Files.removeIfPresent(marker)
		local function appender(id: string, after: { string }?): Gate.ProducerDraft
			return {
				id = id,
				kind = "command",
				argv = if WINDOWS
					then { "cmd", "/c", ("echo %s>>%s"):format(id, (string.gsub(marker, "/", "\\"))) }
					else { "/bin/sh", "-c", 'printf "%s " "$1" >> ' .. marker, "sh", id },
				after = after,
			}
		end
		local ordered = runIn(
			"ordered",
			{ appender("third", { "second" }), appender("second", { "first" }), appender("first", nil) }
		)
		assert(ordered.acceptance.verdict == "release")
		expect(fs.readFileToString(marker)):toEqual(
			if WINDOWS then "first\r\nsecond\r\nthird\r\n" else "first second third "
		)
	end)

	it("accepts only the current run's report and refuses missing, foreign, malformed or stale reports", function()
		local function stage(runId: string, id: string, bound: string, name: string): string
			local dir = `{ROOT}/{runId}`
			Files.ensureDirectory(dir)
			local source = `{dir}/{id}-source.json`
			Lute.gate.writeReport(source, bound, reportOf(name, "probe"))
			return source
		end
		local runId = "bound-1"
		local outcome = runIn("bound", {
			sh("silent", "true", { report = {} }),
			{
				id = "current",
				kind = "command",
				argv = copy(stage(runId, "current", runId, "check-one")),
				report = { cases = { "check-one" } },
			},
			{
				id = "foreign",
				kind = "command",
				argv = copy(stage(runId, "foreign", "another-run", "check-one")),
				report = {},
			},
			sh("garbage", 'printf "not json" > "$1"', { report = {} }),
		}, nil, runId)
		assert(
			recordOf(outcome, "silent").status == "failed"
				and recordOf(outcome, "current").status == "passed"
				and recordOf(outcome, "current").reportAccounted
		)
		assert(
			recordOf(outcome, "foreign").status == "failed"
				and recordOf(outcome, "garbage").status == "failed"
				and outcome.acceptance.verdict == "failed"
		)
		expect(recordOf(outcome, "silent").detail):toContain "without the expected report"
		expect(recordOf(outcome, "foreign").detail):toContain "not the current run"

		local staleDir = ROOT .. "/stale-1"
		Files.ensureDirectory(staleDir)
		Lute.gate.writeReport(staleDir .. "/probe.report.json", "stale-1", reportOf("old", "probe"))
		local stale = runIn("stale", { sh("probe", "true", { report = {} }) }, nil, "stale-1")
		expect(recordOf(stale, "probe").status):toEqual "failed"
		expect(recordOf(stale, "probe").detail):toContain "no report file was written"
	end)
end)

describe("test modules, isolation, selection and persistence on the Lute host", function()
	local function cutting(hung: string): (LuteRuntime.Runtime, { [string]: string })
		local runtime = table.clone(LuteRuntime)
		runtime.process = table.clone(runtime.process)
		local run, limits: { [string]: string } = runtime.process.run, {}
		runtime.process.run = function(argv: { string }, options: LuteRuntime.RunOptions?): LuteRuntime.ProcessResult
			local worker = assert(table.find(argv, "examples/worker.luau"))
			local locator = Lute.decodeBatch(fs.readFileToString(argv[worker + 1])).units[1].locator
			local marker = table.find(argv, "verify-bounded") or assert(table.find(argv, "watch"))
			limits[locator] = argv[marker + 1]
			local cmd = table.clone(argv)
			if locator == hung then
				cmd[marker + 1] = "1"
			end
			return run(cmd, options)
		end
		return runtime, limits
	end

	it("runs spec modules, fails empty/broken/missing modules and missing workers", function()
		local good = fixture("good", 'return function(h) h:case("fine", function(c) c:expect(1):toBe(1) end) end')
		local empty = fixture("empty", "return function() end")
		local broken = fixture("broken", 'return function() error("registration broke", 0) end')
		local missing = ROOT .. "/modules/absent.verify.luau"

		local ok = runIn("modules-ok", { specs({ good }, { deadlineSeconds = 60 }) })
		assert(
			recordOf(ok, "specs").status == "passed"
				and recordOf(ok, "specs").reportAccounted
				and ok.acceptance.verdict == "release"
		)

		local eOut = runIn("modules-empty", { specs({ empty }, { deadlineSeconds = 60 }) })
		assert(recordOf(eOut, "specs").status == "failed")
		expect(recordOf(eOut, "specs").detail):toContain "reported no case"

		local bOut = runIn("modules-broken", { specs({ broken }, { deadlineSeconds = 60 }) })
		assert(recordOf(bOut, "specs").status == "failed" and bOut.acceptance.verdict == "failed")

		local mOut = runIn("modules-missing", { specs({ missing }, { deadlineSeconds = 60 }) })
		assert(recordOf(mOut, "specs").status == "failed" and mOut.execution.report.failed >= 1)

		local noWorker = Lute.gate.run(
			Gate.define {
				id = "no-worker",
				producers = {
					{ id = "specs", kind = "tests", worker = "examples/none.luau", locators = { "x.verify.luau" } },
				},
			},
			{ directory = ROOT, runId = "no-worker" }
		)
		assert(recordOf(noWorker, "specs").status == "failed" and not noWorker.acceptance.releasable)
	end)

	it("isolates sources, reuses pooled workers, attributes faults and handles merge refusals", function(_, caseContext)
		fixture("leak-state", "return { leaked = false }")
		local polluter = fixture(
			"polluter",
			'local s = require("./leak-state.verify") return function(h) h:case("pollutes", function() s.leaked = true end) end'
		)
		local observer = fixture(
			"observer",
			'local s = require("./leak-state.verify") return function(h) h:case("clean", function(c) c:expect(s.leaked):toBe(false) end) end'
		)

		local shared = runIn("shared-process", { specs { polluter, observer } })
		assert(recordOf(shared, "specs").status == "failed")
		expect(recordOf(shared, "specs").detail):toContain "observer.verify.luau::clean"
		expect(recordOf(runIn("pooled-process", { specs({ polluter, observer }, { workers = 2 }) }), "specs").status):toEqual "passed"
		local iso = runIn("isolated-process", { specs({ polluter, observer }, { isolate = true, workers = 2 }) })
		assert(
			recordOf(iso, "specs").status == "passed"
				and #iso.producers == 1
				and Gate.testCases(iso).total == 2
				and iso.acceptance.verdict == "release"
		)

		local sources: { string } = {}
		for i = 1, 5 do
			table.insert(
				sources,
				fixture(
					"pool-" .. i,
					'local p = require "@std/process"\nreturn function(h) h:case("worker-" .. p.pid(), function() end) end'
				)
			)
		end
		local pooled = Gate.testCases(runIn("pool-reuse", { specs(sources, { workers = 2 }) }))
		expect(pooled.passed):toEqual(5)
		local pids: { [string]: boolean }, pidCount = {}, 0
		for _, res in pooled.results do
			local pid = assert(res.name:match "worker%-(%d+)$")
			if not pids[pid] then
				pids[pid], pidCount = true, pidCount + 1
			end
		end
		expect(pidCount):toEqual(2)

		local good =
			fixture("isolated-good", 'return function(h) h:case("fine", function(c) c:expect(1):toBe(1) end) end')
		local broken = fixture("isolated-broken", 'return function() error("registration broke", 0) end')
		local hung = fixture("isolated-hung", "while true do end")
		local missing = ROOT .. "/modules/isolated-absent.verify.luau"
		local faults = GateRuntime.create((cutting(hung))).run(
			Gate.define {
				id = "isolated-faults",
				producers = { specs({ good, broken, missing, hung }, { isolate = true, workers = 4 }) },
			},
			{ directory = ROOT, runId = "isolated-faults" }
		)
		local fRec, fCases = recordOf(faults, "specs"), Gate.testCases(faults)
		assert(
			fRec.status == "failed"
				and fCases.total == 4
				and fCases.passed == 1
				and fCases.failed + fCases.timedOut == 3
		)
		local badSrcs: { string } = {}
		for _, res in fCases.results do
			if res.status ~= "passed" then
				table.insert(badSrcs, tostring(res.source))
			end
		end
		table.sort(badSrcs)
		local expSrcs = { broken, hung, missing }
		table.sort(expSrcs)
		expect(badSrcs):toEqual(expSrcs)
		expect(fRec.detail):toContain "3 of 4 reported case(s) did not pass"
		expect(faults.acceptance.failed):toEqual { "specs" }

		local first = fixture("duplicate-first", 'return function(h) h:case("collision", function() end) end')
		local second = fixture("duplicate-second", 'return function(h) h:case("collision", function() end) end')
		local worker = fixture(
			"duplicate-worker",
			'local L = require("../../../../src/lute")\nL.worker({ load = function(l) return require("../../../../" .. string.sub(l, 1, -6)) end }, { caseIdStyle = "bare" })'
		)
		local controller = fixture(
			"duplicate-controller",
			string.format(
				'local L, G = require("../../../../src/lute"), require("../../../../src/gate")\nlocal o = L.gate.run(G.define({ id = "duplicate-terminal", producers = {{ id = "specs", kind = "tests", worker = %q, locators = {%q, %q}, isolate = true, workers = 2, deadlineSeconds = 6 }} }), {directory = %q})\nassert(o.producers[1].status == "failed" and string.find(o.producers[1].detail or "", "duplicate result id", 1, true) and o.acceptance.verdict == "failed")',
				worker,
				first,
				second,
				ROOT .. "/duplicate-terminal"
			)
		)
		local dupRes = require("../src/lute/bounded").run({ tostring(process.execPath()), "run", controller }, 8)
		assert(not dupRes.timedOut and dupRes.exitcode == 0)

		local bGood =
			fixture("budget-good", 'return function(h) h:case("fine", function(c) c:expect(1):toBe(1) end) end')
		local bHung = fixture("budget-hung", "while true do end")
		local rt, limits = cutting(bHung)
		local dlOut = GateRuntime.create(rt).run(
			Gate.define {
				id = "source-deadline",
				producers = { specs({ bHung, bGood }, { isolate = true, workers = 1, sourceDeadlineSeconds = 120 }) },
			},
			{ directory = ROOT, runId = "source-deadline" }
		)
		caseContext:attach("source-deadline-outcome.json", "application/json", Lute.encode(dlOut))
		expect(limits):toEqual { [bHung] = "120", [bGood] = "120" }
		local dlCases = Gate.testCases(dlOut)
		assert(dlCases.passed == 1 and dlCases.timedOut == 1)
		for _, res in dlCases.results do
			if res.status == "timed_out" then
				expect(res.source):toEqual(bHung)
			end
		end
		expect(function()
			Gate.define {
				id = "g",
				producers = {
					{ id = "t", kind = "tests", worker = "w", locators = { "a" }, sourceDeadlineSeconds = 1 },
				},
			}
		end):toThrow "needs isolate = true"
	end)

	it("filters workers by tier/name, substitutes tier in commands and persists/reruns outcomes", function()
		local tiered = fixture(
			"tiered",
			'return function(h) h:case("quick", {tags = {"tier:fast"}, run = function() end}) h:case("long", {tags = {"tier:slow"}, run = function() end}) h:case("always", function() end) end'
		)
		local tGate = Gate.define {
			id = "tier-args",
			producers = { specs({ tiered }, { tier = "fast" }), sh("other", "echo ok") },
		}
		local tOut = Lute.gate.run(tGate, { directory = ROOT, runId = "tier-args", selection = { tiers = { "fast" } } })
		local tRec = recordOf(tOut, "specs")
		assert(tRec.status == "passed" and #tRec.deselected == 1 and tOut.acceptance.verdict == "selected")
		expect(tRec.deselected[1]):toContain "long"
		expect(tOut.scope.deselected):toEqual(tRec.deselected)
		expect(tOut.acceptance.skippedByTier):toEqual {}
		expect(tOut.acceptance.notSelected):toEqual { "other" }
		local missCase = Lute.gate.run(
			tGate,
			{ directory = ROOT, runId = "named-case", selection = { ids = { "specs" }, cases = { "x" } } }
		)
		assert(missCase.acceptance.verdict == "failed")
		expect(missCase.acceptance.reasons[1]):toContain "were not found"

		local named = fixture(
			"named",
			'return function(h) h:case("opens the door", function() end) h:case("closes the window", function() end) end'
		)
		local nGate = Gate.define { id = "name-args", producers = { specs { named }, sh("other", "echo ok") } }
		local hit =
			Lute.gate.run(nGate, { directory = ROOT, runId = "name-hit", selection = { nameContains = "the door" } })
		assert(
			recordOf(hit, "specs").status == "passed"
				and #recordOf(hit, "specs").deselected == 1
				and hit.acceptance.verdict == "selected"
		)
		expect(hit.acceptance.notSelected):toEqual { "other" }
		expect(
			Lute.gate.run(nGate, { directory = ROOT, runId = "name-miss", selection = { nameContains = "garage" } }).acceptance.verdict
		):toEqual "failed"

		local cmdGate = Gate.define {
			id = "tier-command",
			producers = {
				{
					id = "probe",
					kind = "command",
					argv = if WINDOWS
						then { "cmd", "/c", "if x{tier}==xfast (exit 0) else (exit 1)" }
						else { "/bin/sh", "-c", 'test "$1" = fast', "sh", "{tier}" },
					tier = "fast",
				},
				sh("other", "echo ok"),
			},
		}
		expect(
			recordOf(
				Lute.gate.run(cmdGate, { directory = ROOT, runId = "tier-command", selection = { tiers = { "fast" } } }),
				"probe"
			).status
		):toEqual "passed"
		expect(recordOf(Lute.gate.run(cmdGate, { directory = ROOT, runId = "tier-command-none" }), "probe").status):toEqual "failed"

		local malGate = Gate.define { id = "malformed-outcome", producers = { sh("probe", "true") } }
		local malDir = ROOT .. "/malformed-outcome"
		Files.ensureDirectory(malDir)
		fs.writeStringToFile(
			malDir .. "/latest.json",
			Lute.encode { schemaVersion = Gate.SCHEMA_VERSION, gate = malGate.id, digest = malGate.digest }
		)
		local malOut, malReason = Lute.gate.last(malGate, { directory = malDir })
		assert(malOut == nil)
		expect(malReason):toContain "invalid"

		local build: Gate.ProducerDraft = table.clone(sh("assemble", "false"))
		build.kind = "build"
		local bGate = Gate.define { id = "rerun-build", producers = { build, sh("probe", "true") } }
		local bFirst = Lute.gate.run(bGate, { directory = ROOT .. "/rerun-build", runId = "rerun-build-1" })
		assert(recordOf(bFirst, "assemble").kind == "build" and recordOf(bFirst, "assemble").status == "failed")
		local bLast, bReason = Lute.gate.last(bGate, { directory = ROOT .. "/rerun-build" })
		assert(bReason == nil)
		local bSel = assert(Gate.rerun(assert(bLast)))
		expect(bSel.ids):toEqual { "assemble" }
		local bAgain =
			Lute.gate.run(bGate, { directory = ROOT .. "/rerun-build", runId = "rerun-build-2", selection = bSel })
		assert(recordOf(bAgain, "assemble").status == "failed" and recordOf(bAgain, "probe").status == "not_selected")

		local bad = fixture(
			"rerun-bad",
			'return function(h) h:case("fails", function(c) c:expect(1):toBe(2) end) h:case("holds", function(c) c:expect(1):toBe(1) end) end'
		)
		local rGate = Gate.define { id = "rerun-gate", producers = { specs { bad } } }
		expect(Lute.gate.run(rGate, { directory = ROOT .. "/rerun", runId = "rerun-1" }).acceptance.verdict):toEqual "failed"
		local rLast = assert(Lute.gate.last(rGate, { directory = ROOT .. "/rerun" }))
		expect(rLast.runId):toEqual "rerun-1"
		local rSel = assert(Gate.rerun(rLast))
		expect(rSel.ids):toEqual { "specs" }
		expect(#assert(rSel.cases)):toEqual(1)
		local rAgain = Lute.gate.run(rGate, { directory = ROOT .. "/rerun", runId = "rerun-2", selection = rSel })
		assert(
			recordOf(rAgain, "specs").status == "failed"
				and #recordOf(rAgain, "specs").deselected == 1
				and rAgain.acceptance.verdict == "failed"
		)
		local other = Gate.define { id = "other-gate", producers = { specs { bad } } }
		local ref, refReason = Lute.gate.last(other, { directory = ROOT .. "/rerun" })
		assert(ref == nil)
		expect(refReason):toContain "another gate"
		local none, absent = Lute.gate.last(rGate, { directory = ROOT .. "/never" })
		assert(none == nil)
		expect(absent):toContain "no earlier outcome"
	end)
end)

describe("the gate command line", function()
	local function talk(): ({ string }, GateRuntime.Gate)
		local lines: { string }, runtime = {}, table.clone(LuteRuntime)
		runtime.stdio = {
			print = function(line: string)
				table.insert(lines, line)
			end,
		}
		return lines, GateRuntime.create(runtime)
	end

	local function draft(modules: { string }): Gate.Draft
		return { id = "cli-gate", producers = { sh("alpha", "echo ok"), specs(modules, { deadlineSeconds = 30 }) } }
	end

	local function joined(lines: { string }): string
		return table.concat(lines, "\n")
	end

	it("handles CLI flags, census/silent narrowing, watchdog kills and error exit codes", function()
		local named = fixture(
			"cli-named",
			'return function(h) h:case("opens the door", function() end) h:case("closes the window", function() end) end'
		)
		local lines, cli = talk()
		local opts: GateRuntime.CliOptions = { options = { directory = ROOT .. "/cli" } }
		assert(cli.cli(draft { named }, { "--list" }, opts) == 0)
		expect(joined(lines)):toContain "alpha"
		assert(cli.cli(draft { named }, {}, opts) == 0)
		expect(joined(lines)):toContain "gate: PASSED"
		assert(cli.cli(draft { named }, { "--only", "alpha" }, opts) == 0)
		expect(joined(lines)):toContain "NARROWED"
		assert(cli.cli(draft { named }, { "--name", "door" }, opts) == 0)
		expect(joined(lines)):toContain 'name "door"'
		assert(cli.cli(draft { named }, { "--explain", "alpha" }, opts) == 0)
		assert(cli.cli(draft { named }, { "--only", "alpha", "--rerun" }, opts) == 0)

		if not WINDOWS then
			local endings: { { signal: string, exitcode: number } } =
				{ { signal = "KILL", exitcode = 137 }, { signal = "TERM", exitcode = 143 } }
			for _, ending in endings do
				local kLines, kCli = talk()
				local killed: Gate.Draft = {
					id = "killed-watchdog",
					producers = {
						sh("slow", "kill -" .. ending.signal .. ' "$PPID"; sleep 1; exit 7', { deadlineSeconds = 3 }),
					},
				}
				expect(kCli.cli(killed, {}, { options = { directory = ROOT .. "/killed-watchdog" } })):toEqual(1)
				local out = joined(kLines)
				expect(out):toContain "gate: FAILED"
				expect(out):toContain(tostring(ending.exitcode))
				expect(string.find(out, "releasable)", 1, true)):toBe(nil)
			end
		end

		local sFirst = fixture("cli-silent-a", 'return function(h) h:case("opens", function() end) end')
		local sQuiet = fixture("cli-silent-b", "return function() end")
		local sBase = draft { sFirst, sQuiet }
		sBase.producers[2].silent = { sQuiet }
		local sOpts: GateRuntime.CliOptions = { options = { directory = ROOT .. "/cli-silent" } }
		assert(cli.cli(sBase, {}, sOpts) == 0 and cli.cli(sBase, { "--file", sFirst }, sOpts) == 0)

		local cFirst = fixture(
			"cli-census-a",
			'return function(h) h:case("opens", function() end) h:case("closes", function() end) end'
		)
		local cSecond = fixture("cli-census-b", 'return function(h) h:case("lone", function() end) end')
		local function census(missing: string?): Gate.Draft
			local base = draft { cFirst, cSecond }
			local ids = { cFirst .. "::opens", cFirst .. "::closes", cSecond .. "::lone" }
			if missing ~= nil then
				table.insert(ids, missing)
			end
			base.producers[2].cases = ids
			return base
		end
		local cLines, cCli = talk()
		local cOpts: GateRuntime.CliOptions = { options = { directory = ROOT .. "/cli-census" } }
		for _, args in
			{
				{},
				{ "--file", cFirst },
				{ "--file", cSecond },
				{ "--name", "lone" },
				{ "--only", "specs", "--case", cSecond .. "::lone" },
			}
		do
			expect(cCli.cli(census(), args, cOpts)):toEqual(0)
		end
		expect(cCli.cli(census(cSecond .. "::absent"), { "--file", cFirst }, cOpts)):toEqual(0)
		expect(cCli.cli(census(cFirst .. "::absent"), { "--file", cFirst }, cOpts)):toEqual(1)
		expect(joined(cLines)):toContain "missing case(s)"
		expect(cCli.cli(census(cSecond .. "::absent"), {}, cOpts)):toEqual(1)
		local loose = census()
		loose.producers[2].cases = { "opens", "closes", "lone" }
		expect(cCli.cli(loose, { "--file", cFirst }, cOpts)):toEqual(0)

		local fNamed = fixture("cli-file", 'return function(h) h:case("opens the door", function() end) end')
		local fOther = fixture("cli-other", 'return function(h) h:case("lone", function() end) end')
		local fLines, fCli = talk()
		local fOpts: GateRuntime.CliOptions = { options = { directory = ROOT .. "/cli-file" } }
		expect(fCli.cli(draft { fNamed, fOther }, { "--file", fNamed }, fOpts)):toEqual(0)
		expect(joined(fLines)):toContain "NARROWED"
		expect(fCli.cli(draft { fNamed }, { "--file", "nowhere.verify.luau" }, fOpts)):toEqual(2)
		expect(joined(fLines)):toContain "no spec file named nowhere.verify.luau"
		expect(fCli.cli(draft { fNamed }, { "--name", "garage" }, fOpts)):toEqual(1)
		expect(joined(fLines)):toContain "gate: FAILED"
		for _, badArgs in { { "--bogus" }, { "--tier" }, { "--name", "" } } do
			expect(fCli.cli(draft { fNamed }, badArgs, fOpts)):toEqual(2)
		end
		expect(joined(fLines)):toContain "usage:"
		local fresh: GateRuntime.CliOptions = { options = { directory = ROOT .. "/cli-none" } }
		assert(
			fCli.cli(draft { fNamed }, { "--rerun" }, fresh) == 1
				and fCli.cli(draft { fNamed }, { "--explain", "alpha" }, fresh) == 1
		)
		local failing = draft { fNamed }
		table.insert(failing.producers, sh("broken", "exit 3"))
		expect(fCli.cli(failing, {}, fOpts)):toEqual(1)
	end)
end)

return nil
