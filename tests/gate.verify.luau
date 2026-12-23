--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Benchmark = require "../src/benchmark"
local Verify = require "../src/core"
local Gate = require "../src/gate"

type Behavior = { seconds: number?, outcome: ((job: Gate.Job) -> Gate.JobOutcome)?, raises: string? }
type Fake = { executor: Gate.Executor, started: { string }, deadlines: { [string]: number }, peak: number }
type Extra = {
	after: { string }?,
	tier: string?,
	deadlineSeconds: number?,
	exclusive: boolean?,
	argv: { string }?,
	exit: { [number]: Gate.ExitClass }?,
	report: Gate.ReportExpectation?,
}
type Go = { selection: Gate.Selection?, reuse: { [string]: Gate.Reuse }?, capabilities: { string }? }
type Declared = { cases: { string }?, isolate: boolean?, workers: number?, command: { string }? }

local DEFER_75: { [number]: Gate.ExitClass } = { [75] = "deferred" }
local LENIENT: { [number]: Gate.ExitClass } = { [0] = "passed", [2] = "passed" }

local function exited(code: number, stdout: string?, stderr: string?): Gate.JobOutcome
	return { started = true, exitcode = code, timedOut = false, stdout = stdout or "", stderr = stderr or "" }
end

local function withReport(outcome: Gate.JobOutcome, report: unknown): Gate.JobOutcome
	outcome.report = report
	return outcome
end

local function reportOf(cases: { { name: string, pass: boolean } }, source: string?): Verify.Report
	local clock = 0
	local harness = Verify.createHarness {
		now = function()
			clock += 0.001
			return clock
		end,
		source = source,
		prefixIds = false,
	}
	for _, entry in cases do
		harness:case(entry.name, function(context)
			context:expect(entry.pass):toBe(true)
		end)
	end
	return harness:run { executor = "child" }
end

local function envelope(job: Gate.Job, report: Verify.Report): unknown
	return { runId = job.runId, report = report }
end

local function fakeExecutor(behaviors: { [string]: Behavior }): Fake
	local clock, active = 0, 0
	local fake: Fake = {
		started = {},
		deadlines = {},
		peak = 0,
		executor = {
			now = function()
				return clock
			end,
			wait = function(seconds: number)
				clock += seconds
			end,
			start = function(_job: Gate.Job): Gate.Task
				error "replaced below"
			end,
		},
	}
	fake.executor.start = function(job: Gate.Job): Gate.Task
		table.insert(fake.started, job.id)
		fake.deadlines[job.id] = job.deadlineSeconds
		local behavior: Behavior = behaviors[job.id] or {}
		if behavior.raises ~= nil then
			error(behavior.raises, 0)
		end
		active += 1
		fake.peak = math.max(fake.peak, active)
		local finishAt = clock + (behavior.seconds or 0.05)
		return {
			poll = function(): Gate.JobOutcome?
				if clock < finishAt then
					return nil
				end
				active -= 1
				return if behavior.outcome ~= nil then behavior.outcome(job) else exited(0)
			end,
		}
	end
	return fake
end

local function outcomeFake(id: string, fn: (job: Gate.Job) -> Gate.JobOutcome): Fake
	return fakeExecutor { [id] = { outcome = fn } }
end

local function exitFake(id: string, code: number, stdout: string?, stderr: string?): Fake
	return outcomeFake(id, function()
		return exited(code, stdout, stderr)
	end)
end

local function command(id: string, extra: Extra?): Gate.ProducerDraft
	local more: Extra = extra or {}
	return {
		id = id,
		kind = "command",
		argv = more.argv or { "tool", id },
		after = more.after,
		tier = more.tier,
		deadlineSeconds = more.deadlineSeconds,
		exclusive = more.exclusive,
		exit = more.exit,
		report = more.report,
	}
end

local function define(producers: { Gate.ProducerDraft }, policy: Gate.PolicyDraft?): Gate.Definition
	return Gate.define { id = "g", producers = producers, policy = policy }
end

local function go(gate: Gate.Definition, fake: Fake?, options: Go?): Gate.Outcome
	local more: Go = options or {}
	return Gate.run(gate, (fake or fakeExecutor {}).executor, {
		runId = "run-1",
		capabilities = more.capabilities or { "process" },
		pollSeconds = 0.1,
		selection = more.selection,
		reuse = more.reuse,
	})
end

local function recordOf(outcome: Gate.Outcome, id: string): Gate.Record
	for _, record in outcome.producers do
		if record.id == id then
			return record
		end
	end
	error("no record for " .. id)
end

local function expectDefineThrows(draft: Gate.Draft, needle: string)
	expect(function()
		Gate.define(draft)
	end):toThrow(needle)
end

local function expectGoThrows(gate: Gate.Definition, options: Go, needle: string, fake: Fake?)
	expect(function()
		go(gate, fake, options)
	end):toThrow(needle)
end

describe("gate definition", function()
	for _, boundary in { "report duration", "plan deadline", "gate deadline" } do
		it("rejects nonfinite " .. boundary, function()
			local Plan = require "../src/core/plan"
			for _, value in { math.nan, math.huge, -math.huge } do
				if boundary == "report duration" then
					local report = reportOf {}
					report.durationMicros = value
					expect(function()
						Verify.decode(report)
					end):toThrow "durationMicros"
				elseif boundary == "plan deadline" then
					local plan: Verify.PlanDraft =
						{ id = "p", units = { { id = "a", locator = "a" } }, policy = { deadlineSeconds = value } }
					expect(function()
						Plan.validate(plan)
					end):toThrow "deadlineSeconds"
				else
					expectDefineThrows(
						{ id = "g", producers = { command "a" }, policy = { deadlineSeconds = value } },
						"deadlineSeconds"
					)
				end
			end
		end)
	end

	it("rejects duplicate ids, unknown or cyclic dependencies and malformed producers", function()
		local cases: { { draft: Gate.Draft, needle: string } } = {
			{ draft = { id = "g", producers = { command "a", command "a" } }, needle = "duplicate producer id" },
			{
				draft = { id = "g", producers = { command("a", { after = { "ghost" } }) } },
				needle = "unknown producer",
			},
			{
				draft = {
					id = "g",
					producers = { command("a", { after = { "b" } }), command("b", { after = { "a" } }) },
				},
				needle = "cycle",
			},
			{
				draft = { id = "g", producers = { { id = "t", kind = "tests", worker = "w", locators = {} } } },
				needle = "lists no test module",
			},
			{
				draft = { id = "g", producers = { { id = "n", kind = "native", argv = { "x" } } } },
				needle = "must name the host capability",
			},
			{ draft = { id = "g", producers = { { id = "c", kind = "command" } } }, needle = "needs a command" },
			{ draft = { id = "g", producers = { command "bad id" } }, needle = "must start with a letter" },
			{
				draft = { id = "g", producers = { command "a" }, policy = { deferrals = { ghost = "later" } } },
				needle = "unknown producer",
			},
			{
				draft = { id = "g", producers = { command "a" }, policy = { deferrals = { a = " " } } },
				needle = "needs a reason",
			},
			{
				draft = {
					id = "g",
					producers = { { id = "t", kind = "tests", worker = "w", locators = { "l" }, cwd = "dir" } },
				},
				needle = "takes only worker",
			},
			{
				draft = {
					id = "g",
					producers = { { id = "a", kind = "command", argv = { "x" }, env = { [""] = "v" } } },
				},
				needle = "env must map",
			},
		}
		for _, case in cases do
			expectDefineThrows(case.draft, case.needle)
		end
	end)

	it("accepts env, cwd, repeated argv, hands them to executor and binds digest", function()
		local gate = define { { id = "a", kind = "command", argv = { "x", "y", "y" }, env = { K = "v" }, cwd = "dir" } }
		expect(gate.producers[1].env):toEqual { K = "v" }
		expect(gate.producers[1].cwd):toEqual "dir"
		expect(gate.producers[1].argv):toEqual { "x", "y", "y" }

		local seen: Gate.Job? = nil
		local fake = fakeExecutor {}
		local base = fake.executor.start
		fake.executor.start = function(job: Gate.Job): Gate.Task
			seen = job
			return base(job)
		end
		go(gate, fake)
		assert(seen ~= nil and seen.cwd == "dir" and seen.env.K == "v")

		local first = define { command "a" }
		local same = define { command "a" }
		local changed = define { command("a", { argv = { "other" } }) }
		expect(first.digest):toEqual(same.digest)
		expect(first.digest == changed.digest):toEqual(false)
	end)
end)

describe("ordering and concurrency", function()
	it("starts a producer only after what it runs after has passed", function()
		local gate = define(
			{ command("c", { after = { "b" } }), command("b", { after = { "a" } }), command "a" },
			{ concurrency = 3 }
		)
		local fake = fakeExecutor {}
		local outcome = go(gate, fake)
		expect(fake.started):toEqual { "a", "b", "c" }
		expect(fake.peak):toEqual(1)
		expect(outcome.acceptance.verdict):toEqual "release"
	end)

	it("never exceeds the concurrency bound and uses it when allowed", function()
		local producers: { Gate.ProducerDraft } = {}
		for index = 1, 6 do
			table.insert(producers, command("p" .. index))
		end
		for _, bound in { 2, 4 } do
			local fake = fakeExecutor {}
			go(define(producers, { concurrency = bound }), fake)
			expect(fake.peak):toEqual(bound)
		end
		local serial = fakeExecutor {}
		go(define(producers), serial)
		expect(serial.peak):toEqual(1)
		expect(serial.started):toEqual { "p1", "p2", "p3", "p4", "p5", "p6" }
	end)

	it("runs an exclusive producer alone", function()
		local gate = define(
			{ command "a", command("solo", { exclusive = true }), command "b", command "c" },
			{ concurrency = 4 }
		)
		local fake = fakeExecutor { solo = { seconds = 1 } }
		local active, overlapped, base = 0, false, fake.executor.start
		fake.executor.start = function(job: Gate.Job): Gate.Task
			local task = base(job)
			active += 1
			if job.id == "solo" and active > 1 then
				overlapped = true
			end
			return {
				poll = function()
					local outcome = task.poll()
					if outcome ~= nil then
						active -= 1
					end
					return outcome
				end,
			}
		end
		go(gate, fake)
		assert(not overlapped and fake.started[1] == "a" and table.find(fake.started, "solo") ~= nil)
	end)

	it("blocks dependents of failures and stops dispatching under fail-fast", function()
		local depGate = define { command "a", command("b", { after = { "a" } }), command "c" }
		local dep = go(depGate, exitFake("a", 1, "", "boom"))
		expect(recordOf(dep, "a").status):toEqual "failed"
		expect(recordOf(dep, "b").status):toEqual "blocked"
		expect(recordOf(dep, "b").blockedBy):toEqual "a"
		expect(recordOf(dep, "c").status):toEqual "passed"
		expect(dep.acceptance.verdict):toEqual "failed"

		local ffFake = exitFake("a", 2)
		local ff = go(define({ command "a", command "b", command "c" }, { failFast = true }), ffFake)
		expect(ffFake.started):toEqual { "a" }
		expect(recordOf(ff, "b").status):toEqual "not_run"
		expect(recordOf(ff, "c").status):toEqual "not_run"
		expect(ff.acceptance.verdict):toEqual "failed"
	end)
end)

describe("deadlines", function()
	it("clamps a command to the remaining whole-run time and times out what cannot start", function()
		local gate = define(
			{ command("a", { deadlineSeconds = 100 }), command "b", command "c" },
			{ deadlineSeconds = 5 }
		)
		local fake = fakeExecutor { a = { seconds = 6 }, b = { seconds = 1 } }
		local outcome = go(gate, fake)
		assert(fake.deadlines.a <= 5)
		expect(fake.started):toEqual { "a" }
		expect(recordOf(outcome, "b").status):toEqual "timed_out"
		expect(recordOf(outcome, "c").status):toEqual "timed_out"
		expect(recordOf(outcome, "c").detail):toContain "run deadline"
		expect(outcome.acceptance.verdict):toEqual "failed"
	end)

	it("reports an enforced command timeout as timed out with its log", function()
		local gate = define { command("slow", { deadlineSeconds = 2 }) }
		local outcome = go(
			gate,
			outcomeFake("slow", function()
				local result = exited(-1, "partial output", "")
				result.timedOut = true
				result.logReference = "logs/slow.log"
				return result
			end)
		)
		local record = recordOf(outcome, "slow")
		assert(record.status == "timed_out" and record.timedOut == true)
		expect(record.detail):toContain "partial output"
		expect(record.log ~= nil and record.log.reference):toEqual "logs/slow.log"
		assert(outcome.execution.report.timedOut == 1 and outcome.acceptance.releasable == false)
	end)
end)

describe("exit codes and run-bound reports", function()
	it("handles nonzero exits, lenient exit classes and start failures", function()
		local failed = go(define { command "build" }, exitFake("build", 3, "out", "err text"))
		local build = recordOf(failed, "build")
		assert(build.status == "failed" and build.exitcode == 3 and failed.acceptance.verdict == "failed")
		expect(build.detail):toContain "exited 3"
		expect(build.log ~= nil and build.log.stderr):toEqual "err text"

		local lenient = go(define { command("lenient", { exit = LENIENT }) }, exitFake("lenient", 2))
		assert(recordOf(lenient, "lenient").status == "passed" and lenient.acceptance.verdict == "release")

		local ghost = go(define { command "ghost" }, fakeExecutor { ghost = { raises = "no such tool" } })
		expect(recordOf(ghost, "ghost").status):toEqual "failed"
		expect(recordOf(ghost, "ghost").detail):toContain "could not start"
	end)

	it("adopts a valid current-run report and accounts its cases", function()
		local gate = define { command("probe", { report = { cases = { "one", "two" } } }) }
		local outcome = go(
			gate,
			outcomeFake("probe", function(job)
				return withReport(
					exited(0),
					envelope(job, reportOf { { name = "one", pass = true }, { name = "two", pass = true } })
				)
			end)
		)
		local record = recordOf(outcome, "probe")
		assert(record.status == "passed" and record.reportAccounted == true)
		local caseIds = table.clone(record.caseIds)
		table.sort(caseIds)
		expect(caseIds):toEqual { "probe", "probe:one", "probe:two" }
		assert(outcome.execution.report.total == 3 and outcome.acceptance.verdict == "release")
	end)

	it("fails missing, stale, malformed, incomplete and exit-disagreeing reports", function()
		local passing = reportOf { { name = "one", pass = true } }
		local scenarios: { { report: unknown?, runId: string?, cases: { string }?, code: number?, reason: string } } = {
			{ reason = "without the expected report" },
			{ report = passing, runId = "an-earlier-run", reason = "not the current run" },
			{ report = "x", reason = "invalid" },
			{ report = passing, cases = { "one", "missing" }, reason = "absent from the report" },
			{ report = reportOf { { name = "one", pass = false } }, reason = "did not pass" },
			{ report = passing, code = 1, reason = "exited 1" },
		}
		for _, scenario in scenarios do
			local gate = define { command("probe", { report = { cases = scenario.cases } }) }
			local outcome = go(
				gate,
				outcomeFake("probe", function(job)
					local payload = if scenario.report == nil
						then nil
						else { runId = scenario.runId or job.runId, report = scenario.report }
					return withReport(exited(scenario.code or 0), payload)
				end)
			)
			local record = recordOf(outcome, "probe")
			assert(
				record.status == "failed"
					and outcome.acceptance.verdict == "failed"
					and not outcome.acceptance.releasable
			)
			expect(record.detail):toContain(scenario.reason)
			if scenario.code == 1 then
				assert(record.reportAccounted == true and outcome.execution.report.total == 2)
			end
		end
	end)
end)

describe("test modules", function()
	local function gateOf(silent: { string }?): Gate.Definition
		return define {
			{
				id = "specs",
				kind = "tests",
				worker = "worker.luau",
				locators = { "a.verify.luau", "b.verify.luau" },
				silent = silent,
			},
		}
	end

	local function moduleReport(sources: { string }): unknown
		local cases: { { name: string, pass: boolean } } = {}
		for _, source in sources do
			table.insert(cases, { name = source, pass = true })
		end
		local report = reportOf(cases)
		for index, source in sources do
			report.results[index].source = source
		end
		return report
	end

	local function moduleFake(sources: { string }): Fake
		return outcomeFake("specs", function()
			return withReport(exited(0), moduleReport(sources))
		end)
	end

	it("passes covered modules, fails silent or missing reports and exposes module cases", function()
		local full = go(gateOf(), moduleFake { "a.verify.luau", "b.verify.luau" })
		assert(recordOf(full, "specs").status == "passed" and recordOf(full, "specs").reportAccounted == true)
		assert(full.acceptance.verdict == "release" and full.execution.report.total == 3)
		local cases = Gate.testCases(full)
		assert(cases.total == 2 and cases.passed == 2)

		local partial = go(gateOf(), moduleFake { "a.verify.luau" })
		expect(recordOf(partial, "specs").status):toEqual "failed"
		expect(recordOf(partial, "specs").detail):toContain "b.verify.luau"

		local empty = go(gateOf())
		expect(recordOf(empty, "specs").status):toEqual "failed"
		expect(recordOf(empty, "specs").detail):toContain "without the expected report"

		local only = moduleFake { "a.verify.luau" }
		expect(recordOf(go(gateOf { "b.verify.luau" }, only), "specs").status):toEqual "passed"
		local undeclared = go(gateOf {}, only)
		expect(recordOf(undeclared, "specs").status):toEqual "failed"
		expect(recordOf(undeclared, "specs").detail):toContain "b.verify.luau"
		expect((pcall(gateOf, { "c.verify.luau" }))):toEqual(false)
	end)
end)

describe("hosts and deferral", function()
	local native: Gate.Draft = {
		id = "g",
		producers = {
			command "portable",
			{ id = "studio", kind = "native", argv = { "run-native" }, requires = { "native-studio" } },
		},
	}

	it("requires host capabilities and defers only when policy permits", function()
		local missing = go(Gate.define(native))
		assert(recordOf(missing, "studio").status == "unsupported" and missing.acceptance.verdict == "failed")
		assert(not missing.acceptance.releasable and missing.execution.report.unsupported == 1)

		local present = go(Gate.define(native), nil, { capabilities = { "native-studio" } })
		assert(recordOf(present, "studio").status == "passed" and present.acceptance.verdict == "release")

		local deferring = table.clone(native)
		deferring.policy = { deferrals = { studio = "needs an interactive session" } }
		local deferred = go(Gate.define(deferring))
		local rec = recordOf(deferred, "studio")
		assert(rec.status == "deferred" and rec.deferral == "needs an interactive session")
		assert(deferred.acceptance.verdict == "deferred" and not deferred.acceptance.releasable)
		expect(deferred.acceptance.deferred):toEqual { "studio" }
		expect(deferred.execution.report.unsupported):toEqual(1)

		local unpermitted = go(define { command("probe", { exit = DEFER_75 }) }, exitFake("probe", 75))
		expect(recordOf(unpermitted, "probe").status):toEqual "failed"
		expect(recordOf(unpermitted, "probe").detail):toContain "permits none"

		local permitted = define(
			{ command("probe", { exit = DEFER_75 }) },
			{ deferrals = { probe = "tool unavailable here" } }
		)
		local exitDeferred = go(permitted, exitFake("probe", 75))
		assert(recordOf(exitDeferred, "probe").status == "deferred" and exitDeferred.acceptance.verdict == "deferred")
		expect(exitDeferred.execution.report.skipped):toEqual(1)
	end)
end)

describe("selected and complete coverage", function()
	local gate = define {
		command("lint", { tier = "fast" }),
		command("build", { tier = "slow" }),
		command("test", { tier = "slow", after = { "build" } }),
	}

	it("distinguishes complete, selected, dependency-pulled, failed and empty gates", function()
		local full = go(gate)
		assert(full.acceptance.verdict == "release" and full.acceptance.complete and full.acceptance.releasable)
		expect(#full.producers):toEqual(3)

		local fake = fakeExecutor {}
		local partial = go(gate, fake, { selection = { ids = { "lint" } } })
		expect(fake.started):toEqual { "lint" }
		assert(
			partial.acceptance.verdict == "selected"
				and not partial.acceptance.releasable
				and not partial.acceptance.complete
		)
		expect(partial.acceptance.notSelected):toEqual { "build", "test" }
		assert(recordOf(partial, "build").status == "not_selected" and not partial.execution.provenance.complete)

		local depFake = fakeExecutor {}
		local pulled = go(gate, depFake, { selection = { ids = { "test" } } })
		expect(depFake.started):toEqual { "build", "test" }
		assert(recordOf(pulled, "build").pulledByDependency and not recordOf(pulled, "test").pulledByDependency)

		local tier = go(gate, nil, { selection = { tiers = { "slow" } } })
		expect(tier.acceptance.passed):toEqual { "build", "test" }
		expect(tier.acceptance.verdict):toEqual "selected"

		expect(go(gate, nil, { selection = { ids = { "lint", "build", "test" } } }).acceptance.verdict):toEqual "release"
		expect(go(gate, exitFake("lint", 1), { selection = { ids = { "lint" } } }).acceptance.verdict):toEqual "failed"

		local empty = go(Gate.define { id = "empty", producers = {} })
		expect(empty.acceptance.verdict):toEqual "failed"
		expect(empty.acceptance.reasons[1]):toContain "no-cases"
	end)

	it("fails an unknown, empty or non-matching selection", function()
		local cases: { { selection: Gate.Selection, needle: string } } = {
			{ selection = { ids = { "ghost" } }, needle = "unknown producer" },
			{ selection = { tiers = { "nowhere" } }, needle = "unknown tier" },
			{ selection = {}, needle = "must name at least one" },
			{ selection = { ids = { "lint" }, tiers = { "slow" } }, needle = "matches no producer" },
		}
		for _, case in cases do
			expectGoThrows(gate, { selection = case.selection }, case.needle)
		end
	end)
end)

describe("evidence reuse", function()
	local gate = define({ command("probe", { report = {} }), command "other" }, { reuse = { "probe" } })

	it("satisfies allowed reuse, rejects disallowed/invalid/unknown reuse and binds to build", function()
		local passing = reportOf { { name = "one", pass = true } }
		local fake = fakeExecutor {}
		local outcome = go(gate, fake, {
			reuse = { probe = { report = passing, reference = "receipts/probe.json", validatedBy = "caller" } },
		})
		expect(fake.started):toEqual { "other" }
		local rec = recordOf(outcome, "probe")
		assert(rec.reused and rec.reuseReference == "receipts/probe.json" and outcome.acceptance.verdict == "release")
		expect(outcome.acceptance.reused):toEqual { "probe" }
		expect(outcome.execution.report.results[1].limitations[1]):toContain "not produced by this run"

		local denied = define { command("probe", { report = {} }) }
		local refused =
			go(denied, nil, { reuse = { probe = { report = passing, reference = "r", validatedBy = "c" } } })
		assert(recordOf(refused, "probe").status == "failed" and not recordOf(refused, "probe").reused)

		local invalid =
			go(gate, nil, { reuse = { probe = { report = "garbage", reference = "r", validatedBy = "c" } } })
		assert(recordOf(invalid, "probe").status == "failed" and invalid.acceptance.verdict == "failed")

		expectGoThrows(
			gate,
			{ reuse = { ghost = { report = {}, reference = "r", validatedBy = "c" } } },
			"unknown producer"
		)

		local build: Verify.EvidenceBuild = { commit = "c1", tree = "t1", clean = true, digest = "d1" }
		local other: Verify.EvidenceBuild = { commit = "c2", tree = "t2", clean = true, digest = "d2" }
		local function offer(bound: Verify.EvidenceBuild?): Gate.Outcome
			return Gate.run(gate, fakeExecutor({}).executor, {
				runId = "run-1",
				capabilities = { "process" },
				build = build,
				reuse = { probe = { report = passing, reference = "r", validatedBy = "c", build = bound } },
			})
		end
		expect(recordOf(offer(build), "probe").reused):toEqual(true)
		expect(recordOf(offer(other), "probe").status):toEqual "failed"
		expect(recordOf(offer(nil), "probe").detail):toContain "not bound to the build"
		local bound = offer(build)
		assert(bound.build ~= nil and bound.build.digest == "d1")
		expect(bound.execution.report.environment["verify.build.commit"]):toEqual "c1"
	end)
end)

describe("scope, census and explanation", function()
	local function testsGate(extra: Declared?): Gate.Definition
		local more: Declared = extra or {}
		return define {
			{
				id = "specs",
				kind = "tests",
				worker = "worker.luau",
				locators = { "a.verify.luau" },
				tier = "fast",
				cases = more.cases,
				isolate = more.isolate,
				workers = more.workers,
				command = more.command,
			},
			command("slow-check", { tier = "slow" }),
			command "untiered",
		}
	end

	local function sourced(names: { string }, selection: Verify.Selection?): Verify.Report
		local clock = 0
		local harness = Verify.createHarness {
			now = function()
				clock += 0.001
				return clock
			end,
			prefixIds = false,
		}
		for _, name in names do
			harness:case(name, { id = name, run = function() end })
		end
		local report = harness:run { executor = "child", selection = selection }
		for _, result in report.results do
			result.source = "a.verify.luau"
		end
		return report
	end

	local function answering(report: Verify.Report, onJob: ((Gate.Job) -> ())?): Fake
		return outcomeFake("specs", function(job)
			if onJob ~= nil then
				onJob(job)
			end
			return withReport(exited(0), report)
		end)
	end

	it("passes worker command, tiers, cases, name and source filters to workers", function()
		local jobs: { Gate.Job } = {}
		local function recordJob(job: Gate.Job)
			table.insert(jobs, job)
		end
		go(testsGate { command = { "lune", "run" } }, answering(sourced { "one" }, recordJob))
		expect(jobs[1].command):toEqual { "lune", "run" }

		go(
			testsGate(),
			answering(sourced { "one" }, recordJob),
			{ selection = { tiers = { "fast" }, cases = { "one" } } }
		)
		expect(jobs[2].tiers):toEqual { "fast" }
		expect(jobs[2].args):toEqual { "--tier=fast", "--case=one" }

		go(testsGate(), answering(sourced { "one" }, recordJob))
		expect(jobs[3].args):toEqual {}

		local filtered = go(
			testsGate(),
			answering(sourced({ "one", "two" }, { nameContains = "on", account = true }), recordJob),
			{ selection = { nameContains = "on", sources = { "a.verify.luau" } } }
		)
		expect(jobs[4].args):toEqual { "--name=on", "--source=a.verify.luau" }
		assert(
			filtered.acceptance.verdict == "selected"
				and not filtered.scope.complete
				and filtered.scope.nameContains == "on"
		)
		expect(filtered.scope.selected):toEqual { "specs" }
		expect(filtered.acceptance.notSelected):toEqual { "slow-check", "untiered" }
		expect(filtered.scope.label):toContain 'name "on"'
		expect(recordOf(filtered, "slow-check").detail):toContain "only tests producers"
	end)

	it("lists tier skips, states selection and explains outcomes", function()
		local outcome = go(testsGate(), answering(sourced { "one" }), { selection = { tiers = { "fast" } } })
		assert(outcome.acceptance.verdict == "selected" and not outcome.scope.complete)
		expect(outcome.scope.tiers):toEqual { "fast" }
		expect(outcome.scope.selected):toEqual { "specs" }
		expect(outcome.acceptance.skippedByTier):toEqual { "slow-check" }
		expect(outcome.acceptance.notSelected):toEqual { "slow-check", "untiered" }
		expect(recordOf(outcome, "slow-check").detail):toContain "tier slow is not among the selected tier fast"
		expect(recordOf(outcome, "untiered").detail):toContain "declares no tier"
		expect(Gate.format(outcome)):toContain "skipped by tier (1): slow-check"
		expect(Gate.format(outcome)):toContain "scope: selected tier fast"
		expect(Gate.explain(outcome, "slow-check")):toContain "tier slow is not among"
		expect(Gate.explain(outcome, "specs")):toContain "selected by this run: selected tier fast"
		expect(Gate.explain(outcome, "one")):toContain "adopted by producer specs (passed)"
		expect(Gate.explain(outcome, "nothing")):toEqual(nil)

		local complete = go(testsGate(), answering(sourced { "one" }))
		assert(
			complete.scope.complete and complete.scope.label == "complete" and #complete.acceptance.skippedByTier == 0
		)

		local other = go(testsGate(), answering(sourced { "one" }), { selection = { ids = { "untiered" } } })
		expect(Gate.explain(other, "specs")):toContain "not selected"
	end)

	it("fails non-matching or malformed name/source filters", function()
		local empty = go(
			testsGate(),
			answering(sourced({ "one" }, { nameContains = "zzz", account = true })),
			{ selection = { nameContains = "zzz" } }
		)
		expect(empty.acceptance.verdict):toEqual "failed"
		expect(empty.acceptance.reasons[1]):toContain "were not found"
		expect(empty.acceptance.reasons[1]):toContain "zzz"

		local source = go(
			testsGate(),
			answering(sourced({ "one" }, { sources = { "missing.verify.luau" }, account = true })),
			{ selection = { sources = { "missing.verify.luau" } } }
		)
		expect(source.acceptance.verdict):toEqual "failed"
		expect(source.acceptance.reasons[1]):toContain "source missing.verify.luau"

		expectGoThrows(
			testsGate(),
			{ selection = { nameContains = "" } },
			"nonempty string",
			answering(sourced { "one" })
		)
		expectGoThrows(define { command "build" }, { selection = { nameContains = "x" } }, "needs a tests producer")
	end)

	it("counts deselected cases as such and never as passes or failures", function()
		local narrowed = sourced({ "one", "two" }, { ids = { "one" }, account = true })
		expect(narrowed.skipped):toEqual(1)
		local outcome = go(testsGate(), answering(narrowed), { selection = { ids = { "specs" } } })
		assert(
			recordOf(outcome, "specs").status == "passed"
				and outcome.acceptance.verdict == "selected"
				and not outcome.scope.complete
		)
		expect(recordOf(outcome, "specs").deselected):toEqual { "two" }
		expect(outcome.acceptance.deselected):toEqual { "two" }
		expect(sourced({ "one", "two" }, { ids = { "one" } }).total):toEqual(1)

		local deliberate = Verify.createHarness {
			now = function()
				return 0
			end,
			prefixIds = false,
		}
		deliberate:skip("later", "needs a device")
		local skipped = deliberate:run { executor = "child" }
		skipped.results[1].source = "a.verify.luau"
		local refused = go(testsGate(), answering(skipped), { selection = { ids = { "specs" } } })
		expect(recordOf(refused, "specs").status):toEqual "failed"
		expect(recordOf(refused, "specs").deselected):toEqual {}
	end)

	it("enforces declared census on tests and command reports and validates case selections", function()
		expect(
			recordOf(go(testsGate { cases = { "one", "two" } }, answering(sourced { "one", "two" })), "specs").status
		):toEqual "passed"
		for _, case in
			{
				{ declared = { "one", "two" }, got = { "one" }, needle = "missing case(s): two" },
				{ declared = { "one" }, got = { "one", "stray" }, needle = "unexpected case(s): stray" },
				{
					declared = { "one", "two" },
					got = { "one", "stray" },
					needle = "missing case(s): two; unexpected case(s): stray",
				},
			}
		do
			local rec = recordOf(go(testsGate { cases = case.declared }, answering(sourced(case.got))), "specs")
			expect(rec.status):toEqual "failed"
			expect(rec.detail):toContain(case.needle)
		end
		local narrowed = sourced({ "one", "two" }, { ids = { "one" }, account = true })
		expect(recordOf(go(testsGate { cases = { "one", "two" } }, answering(narrowed)), "specs").status):toEqual "passed"

		local function commandGate(exact: boolean): Gate.Definition
			return define { command("probe", { report = { cases = { "one" }, exact = exact } }) }
		end
		local probeFake = outcomeFake("probe", function(job)
			return withReport(
				exited(0),
				envelope(job, reportOf { { name = "one", pass = true }, { name = "two", pass = true } })
			)
		end)
		expect(recordOf(go(commandGate(false), probeFake), "probe").status):toEqual "passed"
		local strict = go(commandGate(true), probeFake)
		expect(recordOf(strict, "probe").status):toEqual "failed"
		expect(recordOf(strict, "probe").detail):toContain "unexpected case(s): two"

		local ghost =
			go(testsGate(), answering(sourced { "one" }), { selection = { ids = { "specs" }, cases = { "ghost" } } })
		expect(ghost.acceptance.verdict):toEqual "failed"
		expect(ghost.acceptance.reasons[1]):toContain "ghost"
		local found = go(testsGate(), answering(narrowed), { selection = { ids = { "specs" }, cases = { "one" } } })
		expect(found.acceptance.verdict):toEqual "selected"
		local owned =
			go(testsGate { cases = { "one" } }, answering(sourced { "one" }), { selection = { cases = { "one" } } })
		expect(owned.scope.selected):toEqual { "specs" }
		expectGoThrows(
			testsGate(),
			{ selection = { cases = { "one" } } },
			"which no producer declares",
			answering(sourced { "one" })
		)
	end)

	it("lists producers with why, proposes reruns and rejects incoherent declarations", function()
		local gate = define {
			{ id = "lint", kind = "command", argv = { "lint" }, tier = "fast", why = "catches style drift" },
			command("test", { after = { "lint" } }),
		}
		local listing = Gate.list(gate)
		expect(listing):toContain "catches style drift"
		expect(listing):toContain "after lint"
		local outcome = go(gate)
		expect(Gate.explain(outcome, "lint")):toContain "why it exists: catches style drift"
		expect(recordOf(outcome, "lint").why):toEqual "catches style drift"

		local broken = reportOf { { name = "good", pass = true }, { name = "bad", pass = false } }
		for _, result in broken.results do
			result.source = "a.verify.luau"
		end
		local again = Gate.rerun(go(testsGate(), answering(broken)))
		expect(again ~= nil and again.ids):toEqual { "specs" }
		expect(again ~= nil and again.cases):toEqual { "bad" }
		expect(Gate.rerun(go(testsGate(), answering(sourced { "one" })))):toEqual(nil)
		local whole = Gate.rerun(go(testsGate(), exitFake("specs", 3)))
		expect(whole ~= nil and whole.cases):toEqual(nil)
		expect(whole ~= nil and whole.ids):toEqual { "specs" }

		expect(testsGate({ workers = 2 }).producers[1].workers):toBe(2)
		local badDrafts: { { draft: Gate.Draft, needle: string } } = {
			{
				draft = { id = "g", producers = { { id = "a", kind = "command", argv = { "x" }, why = " " } } },
				needle = "non-empty explanation",
			},
			{
				draft = { id = "g", producers = { { id = "c", kind = "command", argv = { "x" }, isolate = true } } },
				needle = "only as a tests producer",
			},
			{
				draft = {
					id = "g",
					producers = { { id = "c", kind = "command", argv = { "x" }, command = { "lune", "run" } } },
				},
				needle = "only as a tests producer",
			},
			{
				draft = { id = "g", producers = { command("c", { report = { exact = true } }) } },
				needle = "needs report.cases",
			},
		}
		for _, case in badDrafts do
			expectDefineThrows(case.draft, case.needle)
		end
		expect(function()
			testsGate { cases = {} }
		end):toThrow "at least one case"
		expect(function()
			testsGate { command = {} }
		end):toThrow "must name the program"
	end)
end)

describe("benchmark and collection producers", function()
	local function member(
		name: string,
		line: { now: number },
		step: number,
		budget: number,
		warmup: number?
	): Benchmark.Spec
		return {
			name = name,
			unit = "milliseconds",
			warmup = warmup or 0,
			samples = 3,
			workload = function()
				line.now += step / 1000
			end,
			budget = { p95 = budget },
			environment = { observed = "lab" },
			clock = function()
				return line.now
			end,
		}
	end

	local function collectionOf(line: { now: number }, slowStep: number, slowBudget: number?): Benchmark.Collection
		return {
			name = "group",
			yardstick = {
				run = function()
					line.now += 0.001
				end,
				samples = 2,
				maxSpread = 1,
				maxDrift = 1,
			},
			benchmarks = { member("quick", line, 1, 5), member("lazy", line, slowStep, slowBudget or 5) },
		}
	end

	it("runs single benchmarks and collections, enforces budgets and fingerprints members", function()
		local line = { now = 0 }
		local single = go(define {
			command "build",
			{ id = "speed", kind = "benchmark", benchmark = member("tick", line, 2, 5, 1), after = { "build" } },
		})
		local sRes = single.execution.report.results[2]
		assert(recordOf(single, "speed").status == "passed" and sRes.id == "speed")
		expect(sRes.evidence ~= nil and #sRes.evidence.measurements):toEqual(1)

		local slow = go(define { { id = "speed", kind = "benchmark", benchmark = member("slow", line, 100, 5) } })
		assert(recordOf(slow, "speed").status == "failed" and slow.acceptance.verdict == "failed")

		local collOk = go(define { { id = "speed", kind = "benchmark", collection = collectionOf(line, 2) } })
		local cRes = collOk.execution.report.results[1]
		assert(
			recordOf(collOk, "speed").status == "passed"
				and cRes.id == "speed"
				and collOk.acceptance.verdict == "release"
		)
		expect(cRes.evidence ~= nil and #cRes.evidence.measurements):toEqual(2)

		local collFail = go(define { { id = "speed", kind = "benchmark", collection = collectionOf(line, 50) } })
		assert(recordOf(collFail, "speed").status == "failed" and collFail.acceptance.verdict == "failed")

		local first = define { { id = "speed", kind = "benchmark", collection = collectionOf(line, 2) } }
		local second = define { { id = "speed", kind = "benchmark", collection = collectionOf(line, 2, 6) } }
		local same = define { { id = "speed", kind = "benchmark", collection = collectionOf(line, 2) } }
		expect(first.digest):toEqual(same.digest)
		expect(first.digest ~= second.digest):toEqual(true)
	end)

	it("refuses malformed benchmark and collection producers", function()
		local line = { now = 0 }
		local collection = collectionOf(line, 2)
		local empty = collectionOf(line, 2)
		empty.benchmarks = {}
		local cases: { { draft: Gate.Draft, needle: string } } = {
			{
				draft = {
					id = "g",
					producers = {
						{
							id = "speed",
							kind = "benchmark",
							collection = collection,
							benchmark = member("x", line, 1, 5),
						},
					},
				},
				needle = "one benchmark specification or one benchmark collection",
			},
			{
				draft = { id = "g", producers = { { id = "speed", kind = "benchmark" } } },
				needle = "one benchmark specification or one benchmark collection",
			},
			{
				draft = { id = "g", producers = { { id = "speed", kind = "benchmark", collection = empty } } },
				needle = "at least one benchmark",
			},
			{
				draft = {
					id = "g",
					producers = { { id = "cmd", kind = "command", argv = { "x" }, collection = collection } },
				},
				needle = "command producer",
			},
		}
		for _, case in cases do
			expectDefineThrows(case.draft, case.needle)
		end
	end)
end)

return nil
