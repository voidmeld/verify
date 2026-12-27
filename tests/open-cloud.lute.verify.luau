--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local temporary = require "./temporary"

local json = require "@std/json"
local net = require "@std/net"

local Verify = require "../src/core"
local Plan = require "../src/core/plan"
local Lute = require "../src/lute"
local OpenCloud = require "../src/lute/open-cloud"
local Platform = require "../src/lute/platform"
local Wire = require "../src/lute/wire"
local Channel = require "../src/roblox/report-channel"

local UUID = "123e4567-e89b-12d3-a456-426614174000"
local PATH = "universes/1/places/2/versions/3/luau-execution-sessions/" .. UUID .. "/tasks/" .. UUID
local SECRET = "test-header-value"
local INPUT_PATH = "universes/1/luau-execution-session-task-binary-inputs/abc"
local INPUT: OpenCloud.RunInput = { code = "return 1", runId = "run-1", requires = nil }

type Fake = {
	options: Lute.OpenCloudOptions,
	calls: { Lute.OpenCloudCall },
	clock: { value: number },
	submit: (Lute.OpenCloudCall) -> Lute.OpenCloudExchange,
	states: { Lute.OpenCloudExchange },
	logs: Lute.OpenCloudExchange,
}

local function asString(value: unknown): string
	assert(type(value) == "string")
	return value
end

local function frozen(): number
	return 0
end

local function allow(): Lute.StudioAuthorization
	return { ok = true, reason = nil }
end

local function answer(status: number, value: unknown): Lute.OpenCloudExchange
	return { status = "answered", httpStatus = status, body = Wire.encode(value) }
end

local function report(runId: string, caseId: string, passing: boolean): string
	local harness = Verify.createHarness { now = frozen }
	harness:case(caseId, function(context)
		context:expect(1):toBe(if passing then 1 else 2)
	end)
	return Wire.encode(Channel.envelope(runId, harness:run { executor = "fake-task" }))
end

local function runIdOf(call: Lute.OpenCloudCall): string
	local script = asString(Wire.record(Wire.parse(call.body or "{}")).script)
	return assert(string.match(script, 'local runId = "([^"]+)"'))
end

local function complete(payload: unknown): Lute.OpenCloudExchange
	return answer(200, { path = PATH, state = "COMPLETE", output = { results = payload } })
end

local function fake(caseId: string?, passing: boolean?): Fake
	local self: Fake
	local options: Lute.OpenCloudOptions = {
		universeId = "1",
		placeId = "2",
		versionId = "3",
		authorize = allow,
		request = function(call: Lute.OpenCloudCall): Lute.OpenCloudExchange
			table.insert(self.calls, call)
			if call.purpose == "submit" then
				local answered = self.submit(call)
				if answered.status == "answered" and answered.httpStatus == 200 and #self.states == 0 then
					table.insert(self.states, complete { report(runIdOf(call), caseId or "case", passing ~= false) })
				end
				return answered
			elseif call.purpose == "logs" then
				return self.logs
			end
			local current = self.states[1]
			if #self.states > 1 then
				table.remove(self.states, 1)
			end
			return current
		end,
		requestSeconds = 5,
		pollSeconds = 20,
		pollIntervalSeconds = 2,
		now = function(): number
			return self.clock.value
		end,
		sleep = function(seconds: number)
			self.clock.value += seconds
		end,
	}
	self = {
		calls = {},
		clock = { value = 0 },
		submit = function(): Lute.OpenCloudExchange
			return answer(200, { path = PATH, state = "QUEUED" })
		end,
		states = {},
		logs = answer(200, { luauExecutionSessionTaskLogs = { { messages = { "boot ok", "case done" } } } }),
		options = options,
	}
	return self
end

local function count(self: Fake, purpose: string): number
	local total = 0
	for _, call in self.calls do
		if call.purpose == purpose then
			total += 1
		end
	end
	return total
end

local function session(self: Fake): Lute.OpenCloudSession
	return Lute.openCloud.connect(self.options)
end

local function returnCode(): string
	return "return 1"
end

local function fixedRunId(): string
	return "run-1"
end

describe("Open Cloud execution", function()
	it("handles complete passing, failing, unsupported, FAILED and CANCELLED tasks", function()
		local self = fake("case", true)
		local outcome = session(self).run(INPUT)
		assert(
			outcome.status == "returned"
				and outcome.passed
				and outcome.delivery == "answered"
				and outcome.state == "COMPLETE"
		)
		assert(
			assert(outcome.handle).path == PATH
				and outcome.logs == "boot ok\ncase done"
				and assert(outcome.report).passed == 1
		)
		assert(outcome.timing.polls >= 1 and outcome.timing.submitSeconds ~= nil)
		local submit = self.calls[1]
		assert(
			submit.url
				== "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/3/luau-execution-session-tasks"
		)
		assert(submit.method == "POST" and #submit.digest == 64 and runIdOf(submit) == "run-1")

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
			local out = session(f).run(INPUT)
			assert(out.status == "faulted" and not out.passed and out.state == state and out.report == nil)
			expect(out.detail):toContain(state)
			expect(out.detail):toContain "boom"
			expect(out.logs):toContain "boot ok"
		end

		local harness = Verify.createHarness { now = frozen }
		harness:case("needs", { requires = { "missing" }, run = function() end })
		local unsup = fake()
		unsup.states = { complete { Wire.encode(Channel.envelope("run-1", harness:run { executor = "fake-task" })) } }
		local uOut = session(unsup).run(INPUT)
		assert(uOut.status == "returned" and not uOut.passed and assert(uOut.report).unsupported == 1)
	end)

	it("classifies submit errors and hung submits without retrying", function()
		local rows: { { exchange: Lute.OpenCloudExchange, delivery: string } } = {
			{ exchange = answer(401, {}), delivery = "unsent" },
			{ exchange = answer(403, {}), delivery = "unsent" },
			{ exchange = answer(429, {}), delivery = "unsent" },
			{ exchange = answer(400, {}), delivery = "unsent" },
			{ exchange = answer(500, {}), delivery = "possibly_sent" },
			{ exchange = answer(503, {}), delivery = "possibly_sent" },
			{ exchange = answer(408, {}), delivery = "possibly_sent" },
			{ exchange = { status = "unsent", detail = "no route" }, delivery = "unsent" },
			{ exchange = { status = "unanswered", detail = "reset" }, delivery = "possibly_sent" },
			{ exchange = { status = "answered", httpStatus = 200, body = "not json" }, delivery = "possibly_sent" },
			{ exchange = answer(200, { state = "QUEUED" }), delivery = "possibly_sent" },
		}
		for _, row in rows do
			local self = fake()
			self.submit = function()
				return row.exchange
			end
			local out = session(self).run(INPUT)
			assert(
				out.delivery == row.delivery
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
		for _, call in self.calls do
			assert(call.purpose == "submit" or call.method == "GET")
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
		transient.options.request = function(call: Lute.OpenCloudCall): Lute.OpenCloudExchange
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
		local tOut = session(transient).run(INPUT)
		assert(tOut.passed and #tOut.diagnostics >= 1)

		local fatal = fake()
		fatal.states = { answer(403, {}) }
		local stopped = session(fatal).run(INPUT)
		assert(stopped.status == "faulted" and assert(stopped.handle).path == PATH)
		expect(stopped.detail):toContain "403"
	end)

	it("rejects unbound/malformed reports, unsupported capabilities, wrong paths and authorize refusals", function()
		local cases: { { results: unknown, detail: string } } = {
			{ results = { report("another", "case", true) }, detail = "different run id" },
			{ results = {}, detail = "no run-bound" },
			{ results = { "plain text" }, detail = "no run-bound" },
			{ results = { "" }, detail = "no run-bound" },
			{ results = { json.serialize { ok = true } }, detail = "no run-bound" },
			{ results = { json.serialize { runId = "run-1", report = { total = 1 } } }, detail = "not a valid report" },
			{ results = { report("run-1", "a", true), report("run-1", "b", true) }, detail = "several reports" },
		}
		for _, row in cases do
			local self = fake()
			self.states = { complete(row.results) }
			local out = session(self).run(INPUT)
			assert(not out.passed and out.status == "faulted" and out.report == nil)
			expect(out.detail):toContain(row.detail)
		end
		local missing = fake()
		missing.states = { answer(200, { path = PATH, state = "COMPLETE" }) }
		expect(session(missing).run(INPUT).status):toEqual "faulted"

		local capFake = fake()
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
		for _, path in wrong do
			local self = fake()
			self.submit = function()
				return answer(200, { path = path, state = "QUEUED" })
			end
			local out = session(self).run(INPUT)
			assert(out.status == "faulted" and out.handle == nil and count(self, "poll") == 0)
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

		local denySubmit, seen: { string } = fake(), {}
		denySubmit.options.authorize = function(call: Lute.OpenCloudCall): Lute.StudioAuthorization
			table.insert(seen, call.purpose)
			return { ok = call.purpose ~= "submit", reason = "no submit grant" }
		end
		local dsOut = session(denySubmit).run(INPUT)
		assert(dsOut.status == "refused" and dsOut.detail == "no submit grant" and #denySubmit.calls == 0)
		expect(seen):toEqual { "submit" }

		local raising = fake()
		raising.options.authorize = function(): Lute.StudioAuthorization
			error "policy broke"
		end
		local rOut = session(raising).run(INPUT)
		assert(rOut.status == "refused" and #raising.calls == 0)
		expect(rOut.detail):toContain "policy broke"

		local denyPoll, polled = fake(), false
		denyPoll.options.authorize = function(call: Lute.OpenCloudCall): Lute.StudioAuthorization
			if call.purpose == "poll" then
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
		function(_, caseContext)
			local self, seen: { Lute.OpenCloudOutcome } = fake(), {}
			local host = Lute.openCloud.host {
				connection = self.options,
				codeForBatch = returnCode,
				runId = fixedRunId,
				onOutcome = function(_, outcome: Lute.OpenCloudOutcome)
					table.insert(seen, outcome)
				end,
			}
			expect(host.capabilities):toEqual { "open-cloud-server" }
			expect(host.environment.versionId):toEqual "3"
			local forbidden: Lute.OpenCloudHostOptions = {
				connection = self.options,
				codeForBatch = returnCode,
				capabilities = { "native-physics" },
			}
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
			local second = host.runBatch { id = "b", index = 1, units = { unit } }
			assert(second.status == "returned" and count(self, "submit") == 1 and #seen == 3)

			local unknown = fake()
			unknown.submit = function()
				return answer(503, {})
			end
			local ambiguous = Lute.openCloud.host { connection = unknown.options, codeForBatch = returnCode }
			local one = ambiguous.runBatch { id = "q", index = 1, units = { unit } }
			local two = ambiguous.runBatch { id = "q", index = 1, units = { unit } }
			assert(one.status == "faulted" and count(unknown, "submit") == 1)
			expect(two.detail):toContain "not resubmitted"

			local execHost = Lute.openCloud.host {
				connection = fake("case", false).options,
				codeForBatch = returnCode,
				runId = fixedRunId,
			}
			local draft: Verify.PlanDraft = { id = "open-cloud", units = { { id = "case", locator = "case" } } }
			local plan = Plan.validate(draft)
			local execution = Verify.execute(plan, execHost)
			assert(execution.report.failed == 1 and execution.report.passed == 0)

			local root = temporary(caseContext, "verify-open-cloud-tests")
			local pFake = fake("instance-state", true)
			local result = Platform.run {
				host = "open-cloud",
				entry = "examples/platform-entry.luau",
				caseIds = { "instance-state" },
				output = root,
				cloud = pFake.options,
			}
			assert(result.report.passed == 1 and result.cloud ~= nil and runIdOf(pFake.calls[1]) == result.directory)
			expect(Wire.record(Wire.parse(pFake.calls[1].body or "{}")).script):toContain "'open-cloud'"

			local mismatch = Platform.run {
				host = "open-cloud",
				entry = "examples/platform-entry.luau",
				caseIds = { "instance-state" },
				output = root,
				cloud = fake("other", true).options,
			}
			assert(mismatch.report.passed ~= mismatch.report.total)

			local failing = fake()
			failing.submit = function()
				return answer(401, {})
			end
			local pRefused = Platform.run {
				host = "open-cloud",
				entry = "examples/platform-entry.luau",
				output = root,
				cloud = failing.options,
			}
			expect(pRefused.report.passed):toEqual(0)
			expect(pRefused.report.results[1].failures[1].message):toContain "unsent"
			expect(
				Platform.run({ host = "open-cloud", entry = "examples/platform-entry.luau", output = root }).report.passed
			):toEqual(0)
		end
	)

	it("supports caller-bound runs and separate submit, poll and logs calls", function()
		local self = fake()
		self.states = { complete { "alpha", "beta" } }
		local code = "return { 'alpha', 'beta' }"
		local out = session(self).run { code = code, runId = "task-a", requires = nil, binding = "caller" }
		assert(Wire.record(Wire.parse(self.calls[1].body or "{}")).script == code)
		assert(
			out.binding == "caller"
				and out.status == "returned"
				and not out.passed
				and out.report == nil
				and out.state == "COMPLETE"
		)
		assert(#assert(out.results) == 2 and assert(out.task).path == PATH and assert(out.handle).binding == "caller")

		local failFake = fake()
		failFake.states =
			{ answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR", message = "boom" } }) }
		local fOut = session(failFake).run { code = "error 'x'", runId = "task-b", requires = nil, binding = "caller" }
		assert(fOut.status == "faulted" and assert(fOut.task).state == "FAILED")
		expect(fOut.detail):toContain "SCRIPT_ERROR: boom"

		local split = fake()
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

		local unsent = fake()
		unsent.submit = function(): Lute.OpenCloudExchange
			return answer(403, {})
		end
		local uSub = session(unsent).submit { code = "return 1", runId = "t", requires = nil, binding = "caller" }
		assert(uSub.status == "faulted" and uSub.delivery == "unsent" and uSub.handle == nil)

		local amb = fake()
		amb.submit = function(): Lute.OpenCloudExchange
			return answer(503, {})
		end
		local aSub = session(amb).submit { code = "return 1", runId = "t", requires = nil }
		assert(aSub.delivery == "possibly_sent" and count(amb, "poll") == 0)

		expect(
			session(fake()).poll({ path = PATH, runId = "t", universeId = "1", placeId = "9", versionId = "3" }).status
		):toEqual "refused"
		expect(session(fake()).logs({ path = "x", runId = "t", universeId = "1", placeId = "2", versionId = "3" }).ok):toEqual(
			false
		)
	end)
end)

local function makeCall(body: string?): Lute.OpenCloudCall
	return {
		purpose = if body ~= nil then "submit" else "poll",
		method = if body ~= nil then "POST" else "GET",
		url = "https://apis.roblox.com/cloud/v2/" .. PATH,
		body = body,
		digest = "d",
		universeId = "1",
		placeId = "2",
		versionId = "3",
	}
end

describe("Open Cloud published task and binary transfer", function()
	it("adds caller headers, redacts secrets on error and runs/reconciles published tasks", function()
		local seen: { { url: string, metadata: net.Metadata } }, asked: { Lute.OpenCloudCall } = {}, {}
		local request = OpenCloud.transport {
			headers = function(sent: Lute.OpenCloudCall): { [string]: string }
				table.insert(asked, sent)
				return { ["x-api-key"] = SECRET }
			end,
			fetch = function(url: string, metadata: net.Metadata): net.Response
				table.insert(seen, { url = url, metadata = metadata })
				return { status = 200, body = "{}", headers = {}, ok = true }
			end,
		}
		local posted = request(makeCall '{"script":"return 1"}', 10)
		assert(posted.status == "answered" and posted.httpStatus == 200 and posted.body == "{}")
		local first, headers = seen[1].metadata, assert(seen[1].metadata.headers)
		assert(first.method == "POST" and first.body == '{"script":"return 1"}' and headers["x-api-key"] == SECRET)
		assert(headers["Content-Type"] == "application/json" and headers.Accept == "application/json")
		local polled = request(makeCall(nil), 10)
		assert(
			polled.status == "answered"
				and assert(seen[2].metadata.headers)["Content-Type"] == nil
				and #asked == 2
				and asked[2].purpose == "poll"
		)

		local raising = OpenCloud.transport {
			headers = function()
				return { ["x-api-key"] = SECRET }
			end,
			fetch = function(): net.Response
				error("connection reset while sending " .. SECRET, 0)
			end,
		}(makeCall(nil), 10)
		assert(raising.status == "unanswered" and string.find(raising.detail or "", SECRET, 1, true) == nil)
		local unsent = OpenCloud.transport {
			headers = function()
				error("the key is not configured", 0)
			end,
		}(makeCall(nil), 10)
		assert(unsent.status == "unsent")
		expect(unsent.detail):toContain "the key is not configured"

		local taskFake = fake()
		taskFake.states = { complete { '{"booted":true,"placeVersion":3}', "plain text", 7 } }
		local outcome = OpenCloud.runTask(taskFake.options, { code = "return 'task'", runId = "boot-3" })
		assert(Wire.record(Wire.parse(taskFake.calls[1].body or "{}")).script == "return 'task'")
		assert(
			taskFake.calls[1].url
				== "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/3/luau-execution-session-tasks"
		)
		assert(
			outcome.status == "returned"
				and outcome.delivery == "answered"
				and outcome.runId == "boot-3"
				and outcome.state == "COMPLETE"
		)
		assert(#outcome.results == 3 and outcome.results[1] == '{"booted":true,"placeVersion":3}')
		local decoded = Wire.record(outcome.values[1])
		assert(
			decoded.booted == true
				and decoded.placeVersion == 3
				and outcome.values[2] == "plain text"
				and outcome.values[3] == 7
		)
		assert(outcome.logs == "boot ok\ncase done" and assert(outcome.handle).binding == "caller")

		local failing = fake()
		failing.states =
			{ answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR", message = "boom" } }) }
		local failed = OpenCloud.runTask(failing.options, { code = "error 'x'", runId = "boot-f" })
		assert(failed.status == "faulted" and #failed.results == 0)
		expect(failed.detail):toContain "SCRIPT_ERROR: boom"
		local refused = OpenCloud.runTask(fake().options, { code = "", runId = "boot-r" })
		assert(refused.status == "refused" and refused.delivery == "unsent")

		local slow = fake()
		slow.states = { answer(200, { path = PATH, state = "PROCESSING" }) }
		local waiting = OpenCloud.runTask(slow.options, { code = "return 1", runId = "boot-t" })
		assert(waiting.status == "timed_out" and #waiting.values == 0)
		local handle = assert(waiting.handle)
		slow.states = { complete { '{"ok":true}' } }
		local submits = count(slow, "submit")
		local rec = OpenCloud.reconcileTask(slow.options, handle)
		assert(rec.status == "returned" and Wire.record(rec.values[1]).ok == true and count(slow, "submit") == submits)
		local foreign = table.clone(handle)
		foreign.placeId = "9"
		expect(OpenCloud.reconcileTask(slow.options, foreign).status):toEqual "refused"
	end)

	it("keeps API headers off both signed URLs and returns bytes beside regular values", function()
		local self, seen: { net.Metadata } = fake(), {}
		self.options.request = OpenCloud.transport {
			headers = function()
				return { ["x-api-key"] = SECRET }
			end,
			fetch = function(url: string, metadata: net.Metadata): net.Response
				table.insert(seen, metadata)
				local body = if url == "https://files/upload"
					then ""
					elseif url == "https://files/download" then "out\0"
					elseif url:find "binary%-inputs$" then Wire.encode {
						path = INPUT_PATH,
						uploadUri = "https://files/upload",
					}
					elseif url:find "tasks$" then Wire.encode { path = PATH, state = "QUEUED" }
					elseif url:find "logs$" then "{}"
					else Wire.encode {
						path = PATH,
						state = "COMPLETE",
						binaryOutputUri = "https://files/download",
						output = { results = { 123 } },
					}
				return { ok = true, status = 200, headers = {}, body = body }
			end,
		}
		local path = OpenCloud.uploadInput(self.options, "in\0")
		assert(path == INPUT_PATH and Wire.record(Wire.parse(assert(seen[1].body))).size == 3)
		assert(
			seen[2].method == "PUT"
				and seen[2].body == "in\0"
				and assert(seen[2].headers)["Content-Type"] == "application/octet-stream"
				and assert(seen[2].headers)["x-api-key"] == nil
		)
		local out = OpenCloud.runTask(
			self.options,
			{ runId = "binary", code = "return result", binaryInput = path, enableBinaryOutput = true }
		)
		local sub = Wire.record(Wire.parse(assert(seen[3].body)))
		assert(
			sub.binaryInput == path
				and sub.enableBinaryOutput == true
				and out.binaryOutput == "out\0"
				and assert(seen[5].headers)["x-api-key"] == nil
		)
		expect(out.values):toEqual { 123 }
	end)
end)

local function bundled(self: Fake, respond: (Lute.OpenCloudCall) -> Lute.OpenCloudExchange)
	self.options.request = function(call)
		table.insert(self.calls, call)
		if call.purpose == "input" then
			return answer(200, { path = INPUT_PATH, uploadUri = "https://files/upload" })
		elseif call.purpose == "upload" then
			return answer(200, {})
		elseif call.purpose == "logs" then
			return self.logs
		end
		return respond(call)
	end
	return Lute.openCloud.bundleHost(
		self.options,
		{ { placeId = "2", versionId = "3" }, { placeId = "4", versionId = "5" } }
	)
end

local function pathFor(call: Lute.OpenCloudCall): string
	return (PATH:gsub("places/2/versions/3", "places/" .. call.placeId .. "/versions/" .. call.versionId))
end

local function work(n: number): Lute.OpenCloudBundleInput
	local input: Lute.OpenCloudBundleInput = { bundle = "rbxm", entry = 'entry"\n', batches = {} }
	for index = 1, n do
		table.insert(input.batches, { runId = "r" .. index, payload = { shard = index } })
	end
	return input
end

describe("Open Cloud bundle host", function()
	it("delivers a failed check once with the batch identity and original verdict intact", function()
		local self, id = fake(), ""
		local run = bundled(self, function(call)
			if call.purpose == "submit" then
				id = runIdOf(call)
				return answer(200, { path = PATH, state = "QUEUED" })
			end
			local harness = Verify.createHarness { now = os.clock }
			harness:case("1/case", function()
				error "failed check"
			end)
			local rep = harness:run {
				executor = "cloud",
				environment = { commit = "rev", runId = id, runner = "2", fixture = "1" },
			}
			return complete { Wire.encode(Channel.envelope(id, rep)) }
		end)
		local batches: { Lute.CloudBatch } = {
			{
				commit = "rev",
				groups = {
					{
						id = "fixture",
						paths = { "sample.luau" },
						proof = { source = "sample", ids = "case", seconds = 1, bytes = 1 },
					},
				},
			},
		}
		local received = 0
		local results = Lute.cloudChecks.dispatch(
			run,
			{ { placeId = "2", versionId = "3" } },
			"model",
			batches,
			"checks",
			function(index, result)
				received += 1
				assert(index == 1 and assert(result.outcome.report).failed == 1)
			end
		)
		assert(
			received == 1
				and results[1].outcome.runId == "checks-1"
				and #results[1].attempts == 1
				and count(self, "upload") == 1
				and count(self, "submit") == 1
		)
	end)

	it("tracks unresolved handles per place, rotates versions and shares the rolling rate budget", function()
		local slow = fake()
		slow.options.pollIntervalSeconds, slow.options.pollSeconds = 0.01, 1
		local polls: { number } = {}
		local runSlow = bundled(slow, function(call)
			if call.purpose == "poll" then
				table.insert(polls, slow.clock.value)
			end
			return answer(200, { path = pathFor(call), state = "PROCESSING" })
		end)
		local pending = runSlow(work(20))
		assert(#pending == 20 and pending[1].outcome.status == "timed_out" and polls[201] - polls[1] >= 60)
		assert(not pcall(runSlow, work(1)) and count(slow, "submit") == 20)

		local self, id, times: { number }, places: { string } = fake(), "", {}, {}
		local run = bundled(self, function(call)
			local path = pathFor(call)
			if call.purpose == "submit" then
				id = runIdOf(call)
				table.insert(times, self.clock.value)
				table.insert(places, call.placeId)
				return answer(200, { path = path, state = "QUEUED" })
			end
			return answer(
				200,
				{ path = path, state = "COMPLETE", output = { results = { report(id, "case", id ~= "r3") } } }
			)
		end)
		local results = run(work(6))
		assert(
			count(self, "input") == 1
				and count(self, "upload") == 1
				and count(self, "submit") == 6
				and count(self, "logs") == 1
		)
		expect(places):toEqual { "2", "4", "2", "4", "2", "4" }
		expect(times):toEqual { 0, 0, 0, 0, 0, 60 }
		for index, result in results do
			assert(
				#result.attempts == 1
					and result.outcome.runId == "r" .. index
					and result.outcome.passed == (index ~= 3)
					and assert(result.outcome.report).total == 1
			)
		end
		expect(results[3].outcome.logs):toContain "case done"
		for _, sent in self.calls do
			if sent.purpose == "submit" then
				local body = Wire.record(Wire.parse(assert(sent.body)))
				assert(body.binaryInput == INPUT_PATH and body.timeout == "240s")
				expect(body.script):toContain "DeserializeInstancesAsync"
				expect(body.script):toContain "require(entry)"
				expect(body.script):toContain "shard"
			end
		end
		run(work(5))
		expect(times[11]):toEqual(120)
	end)

	it("backs off on 429/503, replaces internal errors only, never replays faults and validates inputs", function()
		local self, times: { number } = fake(), {}
		local run = bundled(self, function(call)
			table.insert(times, self.clock.value)
			if #times == 1 then
				return answer(429, {})
			elseif #times == 2 or #times == 4 then
				return answer(503, {})
			elseif call.purpose == "submit" then
				return answer(200, { path = pathFor(call), state = "QUEUED" })
			elseif #times == 5 then
				return answer(200, { path = pathFor(call), state = "FAILED", error = { code = "INTERNAL_ERROR" } })
			end
			return answer(
				200,
				{ path = pathFor(call), state = "COMPLETE", output = { results = { report("r1", "case", true) } } }
			)
		end)
		local result = run(work(1))[1]
		expect(times):toEqual { 0, 1, 3, 3, 4, 5, 5 }
		assert(#result.attempts == 2 and result.outcome.passed and count(self, "upload") == 1)
		expect(result.attempts[1].logs):toContain "case done"

		for _, state in { "script", "ambiguous", "submit500", "http", "foreign", "denied" } do
			local f = fake()
			if state == "http" then
				f.options.pollSeconds = 60
			end
			local runF = bundled(f, function(call)
				if state == "ambiguous" then
					return { status = "unanswered" }
				elseif state == "denied" then
					return answer(403, {})
				elseif state == "submit500" and call.purpose == "submit" then
					return answer(500, {})
				elseif call.purpose == "submit" then
					return answer(200, { path = PATH, state = "QUEUED" })
				elseif state == "http" then
					return answer(500, {})
				elseif state == "foreign" then
					return complete { report("foreign", "case", true) }
				end
				return answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR" } })
			end)
			local outcome = runF(work(1))[1].outcome
			assert(outcome.status == "faulted" and count(f, "submit") == 1)
			if state == "http" then
				assert(count(f, "poll") == 6)
			else
				assert(count(f, "poll") <= 1)
			end
		end

		local pollBlip, blipped = fake(), false
		local runBlip = bundled(pollBlip, function(call)
			if call.purpose == "submit" then
				return answer(200, { path = pathFor(call), state = "QUEUED" })
			elseif not blipped then
				blipped = true
				return answer(500, { code = "INTERNAL", message = "unknown exception" })
			end
			return answer(
				200,
				{ path = pathFor(call), state = "COMPLETE", output = { results = { report("r1", "case", true) } } }
			)
		end)
		local timed = work(1)
		timed.timeoutSeconds = 300
		local recovered = runBlip(timed)[1]
		assert(
			recovered.outcome.passed
				and count(pollBlip, "submit") == 1
				and count(pollBlip, "poll") == 2
				and Wire.record(Wire.parse(assert(pollBlip.calls[3].body))).timeout == "300s"
		)

		local vFake = fake()
		local runV = bundled(vFake, vFake.submit)
		local dup = work(2)
		dup.batches[2].runId = "r1"
		local badCap = work(1)
		badCap.batches[1].requires = { "native-physics" }
		local overTimeout = work(1)
		overTimeout.timeoutSeconds = 301
		assert(not pcall(runV, dup) and not pcall(runV, badCap) and not pcall(runV, overTimeout) and #vFake.calls == 0)
	end)
end)

return nil
