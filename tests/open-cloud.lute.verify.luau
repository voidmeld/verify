--!strict

local Test, Brief, temporary = require "./harness", require "./brief", require "./temporary"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local json = require "@std/json"
local Verify, Plan, Lute = require "../src/core", require "../src/core/plan", require "../src/lute"
local Platform, Wire = require "../src/lute/platform", require "../src/lute/wire"
local Channel, CF = require "../src/roblox/report-channel", require "./lib/cloud-fixture"
local UUID, PATH, INPUT = CF.UUID, CF.PATH, CF.INPUT
local frozen, allow, answer, report, runIdOf, complete =
	CF.frozen, CF.allow, CF.answer, CF.report, CF.runIdOf, CF.complete
local fake, count, session = CF.fake, CF.count, CF.session
local returnCode, fixedRunId = constant "return 1", constant "run-1"

describe("Open Cloud execution", function()
	it("handles complete passing, failing, unsupported, FAILED and CANCELLED tasks", function()
		local self = fake("case", true)
		local out = session(self).run(INPUT)
		assert(out.status == "returned" and out.passed and out.delivery == "answered" and out.state == "COMPLETE")
		assert(assert(out.handle).path == PATH and out.logs == "boot ok\ncase done" and assert(out.report).passed == 1)
		assert(out.timing.polls >= 1 and out.timing.submitSeconds ~= nil)
		local sub = self.calls[1]
		assert(
			sub.url == "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/3/luau-execution-session-tasks"
				and sub.method == "POST"
				and #sub.digest == 64
				and runIdOf(sub) == "run-1"
		)
		local failed = session(fake("case", false)).run(INPUT)
		assert(
			failed.state == "COMPLETE"
				and failed.status == "returned"
				and not failed.passed
				and assert(failed.report).failed == 1
		)
		for _, state in { "FAILED", "CANCELLED" } do
			local f = fake()
			f.states = { answer(200, { path = PATH, state = state, error = { code = "INTERNAL", message = "boom" } }) }
			local o = session(f).run(INPUT)
			assert(o.status == "faulted" and not o.passed and o.state == state and o.report == nil)
			expect(o.detail):toContain(state)
			expect(o.detail):toContain "boom"
			expect(o.logs):toContain "boot ok"
		end
		local h = Verify.createHarness { now = frozen }
		h:case("needs", { requires = { "missing" }, run = function() end })
		local unsup = fake()
		unsup.states = { complete { Wire.encode(Channel.envelope("run-1", h:run { executor = "fake-task" })) } }
		local uOut = session(unsup).run(INPUT)
		assert(uOut.status == "returned" and not uOut.passed and assert(uOut.report).unsupported == 1)
	end)

	it("classifies submit errors and hung submits without retrying", function()
		local rows: { { ex: Lute.OpenCloudExchange, del: string } } = {
			{ ex = answer(401, {}), del = "unsent" },
			{ ex = answer(403, {}), del = "unsent" },
			{ ex = answer(429, {}), del = "unsent" },
			{ ex = answer(400, {}), del = "unsent" },
			{ ex = answer(500, {}), del = "possibly_sent" },
			{ ex = answer(503, {}), del = "possibly_sent" },
			{ ex = answer(408, {}), del = "possibly_sent" },
			{ ex = { status = "unsent", detail = "no route" }, del = "unsent" },
			{ ex = { status = "unanswered", detail = "reset" }, del = "possibly_sent" },
			{ ex = { status = "answered", httpStatus = 200, body = "not json" }, del = "possibly_sent" },
			{ ex = answer(200, { state = "QUEUED" }), del = "possibly_sent" },
		}
		for _, row in rows do
			local self = fake()
			self.submit = constant(row.ex)
			local out = session(self).run(INPUT)
			assert(
				out.delivery == row.del
					and not out.passed
					and out.handle == nil
					and count(self, "submit") == 1
					and count(self, "poll") == 0
			)
		end
		local hung = fake()
		hung.options.request = function(): Lute.OpenCloudExchange
			coroutine.yield()
			return { status = "unsent", detail = "unreachable" }
		end
		local hOut = session(hung).run(INPUT)
		assert(hOut.delivery == "possibly_sent" and hOut.status == "timed_out")
	end)

	it("reconciles timed-out handles, refuses foreign handles and retries transient poll errors", function()
		local self = fake()
		self.states = { answer(200, { path = PATH, state = "PROCESSING" }) }
		local conn = session(self)
		local out = conn.run(INPUT)
		assert(out.status == "timed_out" and not out.passed and out.state == "PROCESSING")
		expect(out.detail):toContain "not cancelled"
		local handle = assert(out.handle)
		assert(handle.path == PATH and handle.runId == "run-1")
		for _, c in self.calls do
			assert(c.purpose == "submit" or c.method == "GET")
		end
		self.states = { complete { report("run-1", "case", true) } }
		local rec = conn.reconcile(handle)
		assert(rec.passed and rec.status == "returned" and count(self, "submit") == 1)
		local before = #self.calls
		local foreign: { Lute.OpenCloudHandle } = {
			{ path = PATH, runId = "run-1", universeId = "1", placeId = "9", versionId = "3" },
			{ path = PATH, runId = "run-1", universeId = "1", placeId = "2", versionId = "4" },
			{ path = PATH, runId = "run-1", universeId = "8", placeId = "2", versionId = "3" },
			{ path = "x", runId = "run-1", universeId = "1", placeId = "2", versionId = "3" },
		}
		for _, h in foreign do
			expect(conn.reconcile(h).status):toEqual "refused"
		end
		expect(#self.calls):toEqual(before)
		local transient, created = fake("case", true), false
		transient.options.request = function(call): Lute.OpenCloudExchange
			if call.purpose == "submit" then
				return answer(200, { path = PATH, state = "QUEUED" })
			elseif call.purpose == "logs" then
				return answer(200, {})
			elseif not created then
				created = true
				return answer(503, {})
			end
			return complete { report("run-1", "case", true) }
		end
		local tOut, fatal = session(transient).run(INPUT), fake()
		assert(tOut.passed and #tOut.diagnostics >= 1)
		fatal.states = { answer(403, {}) }
		local stopped = session(fatal).run(INPUT)
		assert(stopped.status == "faulted" and assert(stopped.handle).path == PATH)
		expect(stopped.detail):toContain "403"
	end)

	it("rejects unbound/malformed reports, unsupported capabilities, wrong paths and authorize refusals", function()
		local cases: { { r: unknown, d: string } } = {
			{ r = { report("another", "case", true) }, d = "different run id" },
			{ r = {}, d = "no run-bound" },
			{ r = { "plain text" }, d = "no run-bound" },
			{ r = { "" }, d = "no run-bound" },
			{ r = { json.serialize { ok = true } }, d = "no run-bound" },
			{ r = { json.serialize { runId = "run-1", report = { total = 1 } } }, d = "not a valid report" },
			{ r = { report("run-1", "a", true), report("run-1", "b", true) }, d = "several reports" },
		}
		for _, row in cases do
			local f = fake()
			f.states = { complete(row.r) }
			local out = session(f).run(INPUT)
			assert(not out.passed and out.status == "faulted" and out.report == nil)
			expect(out.detail):toContain(row.d)
		end
		local missing, capFake = fake(), fake()
		missing.states = { answer(200, { path = PATH, state = "COMPLETE" }) }
		expect(session(missing).run(INPUT).status):toEqual "faulted"
		local capOut = session(capFake).run {
			code = "return 1",
			runId = "run-1",
			requires = { "native-physics", "action:input.pointer", "action:instance.create" },
		}
		assert(capOut.status == "refused" and capOut.delivery == "unsent" and #capFake.calls == 0)
		expect(capOut.detail):toContain "native-physics"
		expect(capOut.detail):toContain "action:input.pointer"
		for _, name in Lute.openCloud.UNSUPPORTED do
			expect(#Lute.openCloud.refusedCapabilities { name }):toEqual(1)
		end
		expect(#Lute.openCloud.refusedCapabilities { "action:instance.create" }):toEqual(0)
		local wrong = {
			"universes/1/places/2/versions/4/luau-execution-sessions/" .. UUID .. "/tasks/" .. UUID,
			"universes/1/places/5/versions/3/luau-execution-sessions/" .. UUID .. "/tasks/" .. UUID,
			"universes/9/places/2/versions/3/luau-execution-sessions/" .. UUID .. "/tasks/" .. UUID,
			"universes/1/places/2/versions/3/luau-execution-sessions/" .. UUID .. "/tasks/other",
		}
		for _, p in wrong do
			local f = fake()
			f.submit = constant(answer(200, { path = p, state = "QUEUED" }))
			local out = session(f).run(INPUT)
			assert(out.status == "faulted" and out.handle == nil and count(f, "poll") == 0)
			expect(out.detail):toContain "outside the requested"
		end
		local drift = fake()
		drift.states = { answer(200, { path = wrong[1], state = "COMPLETE" }) }
		local dOut = session(drift).run(INPUT)
		assert(dOut.status == "faulted")
		expect(dOut.detail):toContain "different task path"
		for _, bad in { "", "0", "01", "x", "1.5" } do
			local opts = table.clone(fake().options)
			opts.versionId = bad
			expect((pcall(Lute.openCloud.connect, opts))):toEqual(false)
		end
		local denySubmit, seen: { string }, raising, denyPoll, polled = fake(), {}, fake(), fake(), false
		denySubmit.options.authorize = function(c): Lute.StudioAuthorization
			table.insert(seen, c.purpose)
			return { ok = c.purpose ~= "submit", reason = "no submit grant" }
		end
		local dsOut = session(denySubmit).run(INPUT)
		assert(dsOut.status == "refused" and dsOut.detail == "no submit grant" and #denySubmit.calls == 0)
		expect(seen):toEqual { "submit" }
		raising.options.authorize = function(): Lute.StudioAuthorization
			error "policy broke"
		end
		local rOut = session(raising).run(INPUT)
		assert(rOut.status == "refused" and #raising.calls == 0)
		expect(rOut.detail):toContain "policy broke"
		denyPoll.options.authorize = function(c): Lute.StudioAuthorization
			if c.purpose == "poll" then
				polled = true
				return { ok = false, reason = "poll denied" }
			end
			return allow()
		end
		local dpOut = session(denyPoll).run(INPUT)
		assert(polled and dpOut.status == "faulted" and assert(dpOut.handle).path == PATH)
	end)

	it(
		"maps host batches, reconciles instead of resubmitting, and integrates with Core.execute and Platform.run",
		function(_, ctx)
			local self, seen: { Lute.OpenCloudOutcome } = fake(), {}
			local host = Lute.openCloud.host {
				connection = self.options,
				codeForBatch = returnCode,
				runId = fixedRunId,
				onOutcome = function(_, o)
					table.insert(seen, o)
				end,
			}
			expect({ host.capabilities, host.environment.versionId }):toEqual { { "open-cloud-server" }, "3" }
			local forbidden: Lute.OpenCloudHostOptions =
				{ connection = self.options, codeForBatch = returnCode, capabilities = { "native-physics" } }
			expect((pcall(Lute.openCloud.host, forbidden))):toEqual(false)
			local unit: Verify.PlanUnit = { id = "u", locator = "u", tags = {}, requires = {}, weight = 1 }
			local banned = table.clone(unit)
			banned.requires = { "native-multiplayer" }
			local refused = host.runBatch { id = "r", index = 1, units = { banned } }
			assert(refused.status == "faulted" and #self.calls == 0)
			expect(refused.detail):toContain "native-multiplayer"
			self.states = { answer(200, { path = PATH, state = "PROCESSING" }) }
			local first = host.runBatch { id = "b", index = 1, units = { unit } }
			assert(first.status == "timed_out")
			expect(first.detail):toContain(PATH)
			self.states = { complete { report("run-1", "case", true) } }
			assert(
				host.runBatch({ id = "b", index = 1, units = { unit } }).status == "returned"
					and count(self, "submit") == 1
					and #seen == 3
			)
			local unknown = fake()
			unknown.submit = constant(answer(503, {}))
			local amb = Lute.openCloud.host { connection = unknown.options, codeForBatch = returnCode }
			local one, two =
				amb.runBatch { id = "q", index = 1, units = { unit } },
				amb.runBatch { id = "q", index = 1, units = { unit } }
			assert(one.status == "faulted" and count(unknown, "submit") == 1)
			expect(two.detail):toContain "not resubmitted"
			local execHost = Lute.openCloud.host {
				connection = fake("case", false).options,
				codeForBatch = returnCode,
				runId = fixedRunId,
			}
			local draft: Verify.PlanDraft = { id = "open-cloud", units = { { id = "case", locator = "case" } } }
			local execution = Verify.execute(Plan.validate(draft), execHost)
			assert(execution.report.failed == 1 and execution.report.passed == 0)
			local root, pFake, failing = temporary(ctx, "verify-open-cloud-tests"), fake("instance-state", true), fake()
			local res = Platform.run {
				host = "open-cloud",
				entry = "examples/platform-entry.luau",
				caseIds = { "instance-state" },
				output = root,
				cloud = pFake.options,
			}
			assert(res.report.passed == 1 and res.cloud ~= nil and runIdOf(pFake.calls[1]) == res.directory)
			expect(Wire.record(Wire.parse(pFake.calls[1].body or "{}")).script):toContain "'open-cloud'"
			local mismatch = Platform.run {
				host = "open-cloud",
				entry = "examples/platform-entry.luau",
				caseIds = { "instance-state" },
				output = root,
				cloud = fake("other", true).options,
			}
			assert(mismatch.report.passed ~= mismatch.report.total)
			failing.submit = constant(answer(401, {}))
			local pRef = Platform.run {
				host = "open-cloud",
				entry = "examples/platform-entry.luau",
				output = root,
				cloud = failing.options,
			}
			expect({
				pRef.report.passed,
				Platform.run({ host = "open-cloud", entry = "examples/platform-entry.luau", output = root }).report.passed,
			}):toEqual { 0, 0 }
			expect(pRef.report.results[1].failures[1].message):toContain "unsent"
		end
	)

	it("supports caller-bound runs and separate submit, poll and logs calls", function()
		local self, failFake, split, unsent, amb = fake(), fake(), fake(), fake(), fake()
		self.states = { complete { "alpha", "beta" } }
		local code = "return { 'alpha', 'beta' }"
		local out = session(self).run { code = code, runId = "task-a", requires = nil, binding = "caller" }
		assert(
			Wire.record(Wire.parse(self.calls[1].body or "{}")).script == code
				and out.binding == "caller"
				and out.status == "returned"
				and not out.passed
				and out.report == nil
				and out.state == "COMPLETE"
		)
		assert(#assert(out.results) == 2 and assert(out.task).path == PATH and assert(out.handle).binding == "caller")
		failFake.states =
			{ answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR", message = "boom" } }) }
		local fOut = session(failFake).run { code = "error 'x'", runId = "task-b", requires = nil, binding = "caller" }
		assert(fOut.status == "faulted" and assert(fOut.task).state == "FAILED")
		expect(fOut.detail):toContain "SCRIPT_ERROR: boom"
		split.states = { complete { "done" } }
		local conn = session(split)
		local sub = conn.submit { code = "return 'done'", runId = "task-c", requires = nil, binding = "caller" }
		assert(
			sub.status == "submitted"
				and sub.delivery == "answered"
				and assert(sub.handle).path == PATH
				and #split.calls == 1
		)
		local polled = conn.poll(assert(sub.handle))
		assert(polled.status == "returned" and polled.logs == "" and count(split, "logs") == 0)
		local logs = conn.logs(assert(sub.handle))
		assert(logs.ok and logs.text == "boot ok\ncase done")
		unsent.submit = constant(answer(403, {}))
		local uSub = session(unsent).submit { code = "return 1", runId = "t", requires = nil, binding = "caller" }
		assert(uSub.status == "faulted" and uSub.delivery == "unsent" and uSub.handle == nil)
		amb.submit = constant(answer(503, {}))
		assert(
			session(amb).submit({ code = "return 1", runId = "t", requires = nil }).delivery == "possibly_sent"
				and count(amb, "poll") == 0
		)
		expect({
			session(fake()).poll({ path = PATH, runId = "t", universeId = "1", placeId = "9", versionId = "3" }).status,
			session(fake()).logs({ path = "x", runId = "t", universeId = "1", placeId = "2", versionId = "3" }).ok,
		}):toEqual { "refused", false }
	end)
end)

return nil
