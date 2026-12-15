--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local temporary = require "./temporary"

local Plan = require "../src/core/plan"
local json = require "@std/json"
local Verify = require "../src/core"
local Channel = require "../src/roblox/report-channel"
local Lute = require "../src/lute"
local Platform = require "../src/lute/platform"
local OpenCloud = require "../src/lute/open-cloud"
local Wire = require "../src/lute/wire"
local net = require "@std/net"

local function asString(value: unknown): string
	assert(type(value) == "string")
	return value
end
local UUID = "123e4567-e89b-12d3-a456-426614174000"
local PATH = "universes/1/places/2/versions/3/luau-execution-sessions/" .. UUID .. "/tasks/" .. UUID

type Fake = {
	options: Lute.OpenCloudOptions,
	calls: { Lute.OpenCloudCall },
	clock: { value: number },
	submit: (Lute.OpenCloudCall) -> Lute.OpenCloudExchange,
	states: { Lute.OpenCloudExchange },
	logs: Lute.OpenCloudExchange,
	rewrite: ((string) -> string)?,
}

local function answer(status: number, value: unknown): Lute.OpenCloudExchange
	return { status = "answered", httpStatus = status, body = Wire.encode(value) }
end

local function report(runId: string, caseId: string, passing: boolean): string
	local harness = Verify.createHarness {
		now = function(): number
			return 0
		end,
	}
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
		authorize = function(): Lute.StudioAuthorization
			return { ok = true, reason = nil }
		end,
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
		logs = answer(200, {
			luauExecutionSessionTaskLogs = { { messages = { "boot ok", "case done" } } },
		}),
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

local INPUT: OpenCloud.RunInput = { code = "return 1", runId = "run-1", requires = nil }

describe("Open Cloud execution", function()
	it("a complete task with a bound all-passed report passes and captures logs and timing", function()
		local self = fake("case", true)
		local outcome = session(self).run(INPUT)
		expect(outcome.status):toEqual "returned"
		expect(outcome.passed):toEqual(true)
		expect(outcome.delivery):toEqual "answered"
		expect(outcome.state):toEqual "COMPLETE"
		expect((assert(outcome.handle)).path):toEqual(PATH)
		expect(outcome.logs):toEqual "boot ok\ncase done"
		expect((assert(outcome.report)).passed):toEqual(1)
		expect(outcome.timing.polls >= 1):toEqual(true)
		expect(outcome.timing.submitSeconds ~= nil):toEqual(true)
		local submit = self.calls[1]
		expect(submit.url):toEqual "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/3/luau-execution-session-tasks"
		expect(submit.method):toEqual "POST"
		expect(#submit.digest):toEqual(64)
		expect(runIdOf(submit)):toEqual "run-1"
	end)

	it("a deliberate assertion failure inside a COMPLETE task is a failed run", function()
		local self = fake("case", false)
		local outcome = session(self).run(INPUT)
		expect(outcome.state):toEqual "COMPLETE"
		expect(outcome.status):toEqual "returned"
		expect(outcome.passed):toEqual(false)
		expect((assert(outcome.report)).failed):toEqual(1)
	end)

	it("FAILED and CANCELLED tasks are faults with logs and no report", function()
		for _, state in { "FAILED", "CANCELLED" } do
			local self = fake()
			self.states = {
				answer(200, { path = PATH, state = state, error = { code = "INTERNAL", message = "boom" } }),
			}
			local outcome = session(self).run(INPUT)
			expect(outcome.status):toEqual "faulted"
			expect(outcome.passed):toEqual(false)
			expect(outcome.state):toEqual(state)
			expect(outcome.detail):toContain(state)
			expect(outcome.detail):toContain "boom"
			expect(outcome.report):toBeNil()
			expect(outcome.logs):toContain "boot ok"
		end
	end)

	it("submit errors distinguish unsent from possibly sent and are never retried", function()
		local table_: { { exchange: Lute.OpenCloudExchange, delivery: string } } = {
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
		for _, row in table_ do
			local self = fake()
			self.submit = function()
				return row.exchange
			end
			local outcome = session(self).run(INPUT)
			expect(outcome.delivery):toEqual(row.delivery)
			expect(outcome.passed):toEqual(false)
			expect(outcome.handle):toBeNil()
			expect(count(self, "submit")):toEqual(1)
			expect(count(self, "poll")):toEqual(0)
		end
	end)

	it("a hung submit is possibly sent at its request deadline", function()
		local self = fake()
		self.options.request = function(): Lute.OpenCloudExchange
			coroutine.yield()
			return { status = "unsent", detail = "unreachable" }
		end
		local outcome = session(self).run(INPUT)
		expect(outcome.delivery):toEqual "possibly_sent"
		expect(outcome.status):toEqual "timed_out"
	end)

	it("a poll deadline returns the handle, cancels nothing and can be reconciled", function()
		local self = fake()
		local running = answer(200, { path = PATH, state = "PROCESSING" })
		self.states = { running }
		local connection = session(self)
		local outcome = connection.run(INPUT)
		expect(outcome.status):toEqual "timed_out"
		expect(outcome.passed):toEqual(false)
		expect(outcome.state):toEqual "PROCESSING"
		expect(outcome.detail):toContain "not cancelled"
		local handle = assert(outcome.handle)
		expect(handle.path):toEqual(PATH)
		expect(handle.runId):toEqual "run-1"
		for _, call in self.calls do
			expect(call.purpose == "submit" or call.method == "GET"):toEqual(true)
		end

		self.states = { complete { report("run-1", "case", true) } }
		local reconciled = connection.reconcile(handle)
		expect(reconciled.passed):toEqual(true)
		expect(reconciled.status):toEqual "returned"
		expect(count(self, "submit")):toEqual(1)
	end)

	it("reconcile refuses handles for another place, version or path", function()
		local self = fake()
		local connection = session(self)
		local before = #self.calls
		local variants: { Lute.OpenCloudHandle } = {
			{ path = PATH, runId = "run-1", universeId = "1", placeId = "9", versionId = "3" },
			{ path = PATH, runId = "run-1", universeId = "1", placeId = "2", versionId = "4" },
			{ path = PATH, runId = "run-1", universeId = "8", placeId = "2", versionId = "3" },
			{ path = "x", runId = "run-1", universeId = "1", placeId = "2", versionId = "3" },
		}
		for _, handle in variants do
			expect(connection.reconcile(handle).status):toEqual "refused"
		end
		expect(#self.calls):toEqual(before)
	end)

	it("poll failures: transient answers are retried until the deadline, fatal ones stop", function()
		local transient = fake("case", true)
		local created = false
		transient.options.request = function(call: Lute.OpenCloudCall): Lute.OpenCloudExchange
			if call.purpose == "submit" then
				return answer(200, { path = PATH, state = "QUEUED" })
			elseif call.purpose == "logs" then
				return answer(200, {})
			elseif not created then
				created = true
				return answer(503, {})
			end
			return complete {
				report(
					runIdOf {
						purpose = "submit",
						method = "POST",
						url = "",
						body = json.serialize { script = 'local runId = "run-1"' },
						digest = "",
						universeId = "1",
						placeId = "2",
						versionId = "3",
					},
					"case",
					true
				),
			}
		end
		transient.options.now = function(): number
			return transient.clock.value
		end
		local outcome = session(transient).run(INPUT)
		expect(outcome.passed):toEqual(true)
		expect(#outcome.diagnostics >= 1):toEqual(true)

		local fatal = fake()
		fatal.states = { answer(403, {}) }
		local stopped = session(fatal).run(INPUT)
		expect(stopped.status):toEqual "faulted"
		expect((assert(stopped.handle)).path):toEqual(PATH)
		expect(stopped.detail):toContain "403"
	end)

	it("reports not bound to this run id, missing or malformed are failures", function()
		local cases: { { name: string, results: unknown, detail: string } } = {
			{ name = "other run", results = { report("another", "case", true) }, detail = "different run id" },
			{ name = "no results", results = {}, detail = "no run-bound" },
			{ name = "not json", results = { "plain text" }, detail = "no run-bound" },
			{ name = "empty string", results = { "" }, detail = "no run-bound" },
			{ name = "not an envelope", results = { json.serialize { ok = true } }, detail = "no run-bound" },
			{
				name = "bad report",
				results = { json.serialize { runId = "run-1", report = { total = 1 } } },
				detail = "not a valid report",
			},
			{
				name = "two reports",
				results = { report("run-1", "a", true), report("run-1", "b", true) },
				detail = "several reports",
			},
		}
		for _, row in cases do
			local self = fake()
			self.states = { complete(row.results) }
			local outcome = session(self).run(INPUT)
			expect(outcome.passed):toEqual(false)
			expect(outcome.status):toEqual "faulted"
			expect(outcome.report):toBeNil()
			expect(outcome.detail):toContain(row.detail)
		end
		local missing = fake()
		missing.states = { answer(200, { path = PATH, state = "COMPLETE" }) }
		expect(session(missing).run(INPUT).status):toEqual "faulted"
	end)

	it("a report with skipped or unsupported cases is not a pass", function()
		local harness = Verify.createHarness {
			now = function(): number
				return 0
			end,
		}
		harness:case("needs", {
			requires = { "missing" },
			run = function(_context: Verify.Context) end,
		})
		local self = fake()
		local encoded = Wire.encode(Channel.envelope("run-1", harness:run { executor = "fake-task" }))
		self.states = { complete { encoded } }
		local outcome = session(self).run(INPUT)
		expect(outcome.status):toEqual "returned"
		expect(outcome.passed):toEqual(false)
		expect((assert(outcome.report)).unsupported):toEqual(1)
	end)

	it("cases needing unavailable capabilities are refused before anything is sent", function()
		local self = fake()
		local connection = session(self)
		local outcome = connection.run {
			code = "return 1",
			runId = "run-1",
			requires = { "native-physics", "action:input.pointer", "action:instance.create" },
		}
		expect(outcome.status):toEqual "refused"
		expect(outcome.delivery):toEqual "unsent"
		expect(outcome.detail):toContain "native-physics"
		expect(outcome.detail):toContain "action:input.pointer"
		expect(#self.calls):toEqual(0)
		for _, name in Lute.openCloud.UNSUPPORTED do
			expect(#Lute.openCloud.refusedCapabilities { name }):toEqual(1)
		end
		expect(#Lute.openCloud.refusedCapabilities { "action:instance.create" }):toEqual(0)
	end)

	it("version, place and universe binding is exact", function()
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
			local outcome = session(self).run(INPUT)
			expect(outcome.status):toEqual "faulted"
			expect(outcome.handle):toBeNil()
			expect(outcome.detail):toContain "outside the requested"
			expect(count(self, "poll")):toEqual(0)
		end
		local drift = fake()
		drift.states = { answer(200, { path = wrong[1], state = "COMPLETE" }) }
		local outcome = session(drift).run(INPUT)
		expect(outcome.status):toEqual "faulted"
		expect(outcome.detail):toContain "different task path"
		for _, bad in { "", "0", "01", "x", "1.5" } do
			local options = table.clone(fake().options)
			options.versionId = bad
			local accepted = pcall(Lute.openCloud.connect, options)
			expect(accepted):toEqual(false)
		end
	end)

	it("authorize sees every call and a refusal or raise sends nothing", function()
		local self = fake()
		local seen: { string } = {}
		self.options.authorize = function(call: Lute.OpenCloudCall): Lute.StudioAuthorization
			table.insert(seen, call.purpose)
			return { ok = call.purpose ~= "submit", reason = "no submit grant" }
		end
		local outcome = session(self).run(INPUT)
		expect(outcome.status):toEqual "refused"
		expect(outcome.detail):toEqual "no submit grant"
		expect(#self.calls):toEqual(0)
		expect(seen):toEqual { "submit" }

		local raising = fake()
		raising.options.authorize = function(): Lute.StudioAuthorization
			error "policy broke"
		end
		local raised = session(raising).run(INPUT)
		expect(raised.status):toEqual "refused"
		expect(raised.detail):toContain "policy broke"
		expect(#raising.calls):toEqual(0)

		local watching = fake()
		local polled = false
		watching.options.authorize = function(call: Lute.OpenCloudCall): Lute.StudioAuthorization
			if call.purpose == "poll" then
				polled = true
				return { ok = false, reason = "poll denied" }
			end
			return { ok = true, reason = nil }
		end
		local stopped = session(watching).run(INPUT)
		expect(polled):toEqual(true)
		expect(stopped.status):toEqual "faulted"
		expect((assert(stopped.handle)).path):toEqual(PATH)
	end)

	it(
		"the host maps outcomes to batches, refuses banned requirements and reconciles instead of resubmitting",
		function()
			local self = fake()
			local seen: { Lute.OpenCloudOutcome } = {}
			local host = Lute.openCloud.host {
				connection = self.options,
				codeForBatch = function(): string
					return "return 1"
				end,
				runId = function(): string
					return "run-1"
				end,
				onOutcome = function(_, outcome: Lute.OpenCloudOutcome)
					table.insert(seen, outcome)
				end,
			}
			expect(host.capabilities):toEqual { "open-cloud-server" }
			expect(host.environment.versionId):toEqual "3"
			local forbidden: Lute.OpenCloudHostOptions = {
				connection = self.options,
				codeForBatch = function(): string
					return ""
				end,
				capabilities = { "native-physics" },
			}
			local declared = pcall(Lute.openCloud.host, forbidden)
			expect(declared):toEqual(false)

			local unit: Verify.PlanUnit = {
				id = "u",
				locator = "u",
				tags = {},
				requires = {},
				weight = 1,
			}
			local banned = table.clone(unit)
			banned.requires = { "native-multiplayer" }
			local refused = host.runBatch { id = "r", index = 1, units = { banned } }
			expect(refused.status):toEqual "faulted"
			expect(refused.detail):toContain "native-multiplayer"
			expect(#self.calls):toEqual(0)

			self.states = { answer(200, { path = PATH, state = "PROCESSING" }) }
			local first = host.runBatch { id = "b", index = 1, units = { unit } }
			expect(first.status):toEqual "timed_out"
			expect(first.detail):toContain(PATH)
			self.states = { complete { report("run-1", "case", true) } }
			local second = host.runBatch { id = "b", index = 1, units = { unit } }
			expect(second.status):toEqual "returned"
			expect(count(self, "submit")):toEqual(1)
			expect(#seen):toEqual(3)

			local unknown = fake()
			unknown.submit = function()
				return answer(503, {})
			end
			local ambiguous = Lute.openCloud.host {
				connection = unknown.options,
				codeForBatch = function(): string
					return "return 1"
				end,
			}
			local one = ambiguous.runBatch { id = "q", index = 1, units = { unit } }
			local two = ambiguous.runBatch { id = "q", index = 1, units = { unit } }
			expect(one.status):toEqual "faulted"
			expect(two.detail):toContain "not resubmitted"
			expect(count(unknown, "submit")):toEqual(1)
		end
	)

	it("Core.execute drives the host and a failing case stays a failed verdict", function()
		local self = fake("case", false)
		local host = Lute.openCloud.host {
			connection = self.options,
			codeForBatch = function(): string
				return "return 1"
			end,
			runId = function(): string
				return "run-1"
			end,
		}
		local draft: Verify.PlanDraft = {
			id = "open-cloud",
			units = { { id = "case", locator = "case" } },
		}
		local plan = Plan.validate(draft)
		local execution = Verify.execute(plan, host)
		expect(execution.report.failed):toEqual(1)
		expect(execution.report.passed):toEqual(0)
	end)

	it("platform runs the open-cloud host with the same selection and report path", function(_, caseContext)
		local root = temporary(caseContext, "verify-open-cloud-tests")
		local self = fake("instance-state", true)
		local result = Platform.run {
			host = "open-cloud",
			entry = "examples/platform-entry.luau",
			caseIds = { "instance-state" },
			output = root,
			cloud = self.options,
		}
		expect(result.report.passed):toEqual(1)
		expect(result.cloud ~= nil):toEqual(true)
		expect(runIdOf(self.calls[1])):toEqual(result.directory)
		local script = Wire.record(Wire.parse(self.calls[1].body or "{}")).script
		expect(script):toContain "'open-cloud'"

		local mismatch = fake("other", true)
		local selected = Platform.run {
			host = "open-cloud",
			entry = "examples/platform-entry.luau",
			caseIds = { "instance-state" },
			output = root,
			cloud = mismatch.options,
		}
		expect(selected.report.passed ~= selected.report.total):toEqual(true)

		local failing = fake()
		failing.submit = function()
			return answer(401, {})
		end
		local refused = Platform.run {
			host = "open-cloud",
			entry = "examples/platform-entry.luau",
			output = root,
			cloud = failing.options,
		}
		expect(refused.report.passed):toEqual(0)
		expect(refused.report.results[1].failures[1].message):toContain "unsent"

		local missing = Platform.run {
			host = "open-cloud",
			entry = "examples/platform-entry.luau",
			output = root,
		}
		expect(missing.report.passed):toEqual(0)
	end)

	it("a caller-bound run submits the bytes unchanged and exposes raw results and the raw task", function()
		local self = fake()
		self.states = { complete { "alpha", "beta" } }
		local code = "return { 'alpha', 'beta' }"
		local outcome = session(self).run { code = code, runId = "task-a", requires = nil, binding = "caller" }
		local sent = Wire.record(Wire.parse(self.calls[1].body or "{}")).script
		expect(sent):toEqual(code)
		expect(outcome.binding):toEqual "caller"
		expect(outcome.status):toEqual "returned"
		expect(outcome.passed):toEqual(false)
		expect(outcome.report == nil):toEqual(true)
		expect(outcome.state):toEqual "COMPLETE"
		expect(#(assert(outcome.results))):toEqual(2)
		expect((assert(outcome.task)).path):toEqual(PATH)
		expect((assert(outcome.handle)).binding):toEqual "caller"
	end)

	it("a caller-bound failed task is faulted with the raw task retained", function()
		local self = fake()
		self.states = {
			answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR", message = "boom" } }),
		}
		local outcome = session(self).run { code = "error 'x'", runId = "task-b", requires = nil, binding = "caller" }
		expect(outcome.status):toEqual "faulted"
		expect(outcome.detail):toContain "SCRIPT_ERROR: boom"
		expect((assert(outcome.task)).state):toEqual "FAILED"
	end)

	it("submit returns the task path before any poll, then poll and logs are separate calls", function()
		local self = fake()
		self.states = { complete { "done" } }
		local connection = session(self)
		local submission =
			connection.submit { code = "return 'done'", runId = "task-c", requires = nil, binding = "caller" }
		expect(submission.status):toEqual "submitted"
		expect(submission.delivery):toEqual "answered"
		expect((assert(submission.handle)).path):toEqual(PATH)
		expect(#self.calls):toEqual(1)
		local polled = connection.poll(assert(submission.handle))
		expect(polled.status):toEqual "returned"
		expect(polled.logs):toEqual ""
		expect(count(self, "logs")):toEqual(0)
		local logs = connection.logs(assert(submission.handle))
		expect(logs.ok):toEqual(true)
		expect(logs.text):toEqual "boot ok\ncase done"
	end)

	it("submit reports delivery states without polling and refuses foreign handles", function()
		local unsent = fake()
		unsent.submit = function(): Lute.OpenCloudExchange
			return answer(403, {})
		end
		local refused = session(unsent).submit { code = "return 1", runId = "t", requires = nil, binding = "caller" }
		expect(refused.status):toEqual "faulted"
		expect(refused.delivery):toEqual "unsent"
		expect(refused.handle == nil):toEqual(true)
		local ambiguous = fake()
		ambiguous.submit = function(): Lute.OpenCloudExchange
			return answer(503, {})
		end
		local maybe = session(ambiguous).submit { code = "return 1", runId = "t", requires = nil }
		expect(maybe.delivery):toEqual "possibly_sent"
		expect(count(ambiguous, "poll")):toEqual(0)
		local foreign = session(fake()).poll {
			path = PATH,
			runId = "t",
			universeId = "1",
			placeId = "9",
			versionId = "3",
		}
		expect(foreign.status):toEqual "refused"
		expect(session(fake()).logs({
			path = "x",
			runId = "t",
			universeId = "1",
			placeId = "2",
			versionId = "3",
		}).ok):toEqual(false)
	end)
end)

local SECRET = "test-header-value"

local function call(body: string?): Lute.OpenCloudCall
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

describe("Open Cloud published task", function()
	it("the transport adds caller headers to each call and returns the HTTP answer", function()
		local seen: { { url: string, metadata: net.Metadata } } = {}
		local asked: { Lute.OpenCloudCall } = {}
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
		local posted = request(call '{"script":"return 1"}', 10)
		expect(posted.status):toEqual "answered"
		expect(posted.httpStatus):toEqual(200)
		expect(posted.body):toEqual "{}"
		local first = seen[1].metadata
		expect(first.method):toEqual "POST"
		expect(first.body):toEqual '{"script":"return 1"}'
		local headers = assert(first.headers)
		expect(headers["x-api-key"]):toEqual(SECRET)
		expect(headers["Content-Type"]):toEqual "application/json"
		expect(headers.Accept):toEqual "application/json"
		local polled = request(call(nil), 10)
		expect(polled.status):toEqual "answered"
		expect((assert(seen[2].metadata.headers))["Content-Type"]):toBeNil()
		expect(#asked):toEqual(2)
		expect(asked[2].purpose):toEqual "poll"
	end)

	it("the transport keeps caller header values out of failure details", function()
		local raising = OpenCloud.transport {
			headers = function(): { [string]: string }
				return { ["x-api-key"] = SECRET }
			end,
			fetch = function(_url: string, _metadata: net.Metadata): net.Response
				error("connection reset while sending " .. SECRET, 0)
			end,
		}
		local failed = raising(call(nil), 10)
		expect(failed.status):toEqual "unanswered"
		expect(string.find(failed.detail or "", SECRET, 1, true)):toBeNil()
		local unsent = OpenCloud.transport {
			headers = function(): { [string]: string }
				error("the key is not configured", 0)
			end,
		}(call(nil), 10)
		expect(unsent.status):toEqual "unsent"
		expect(unsent.detail):toContain "the key is not configured"
	end)

	it("runs caller task code on the exact version and returns raw and decoded results", function()
		local self = fake()
		self.states = { complete { '{"booted":true,"placeVersion":3}', "plain text", 7 } }
		local code = "return 'task'"
		local outcome = OpenCloud.runTask(self.options, { code = code, runId = "boot-3" })
		local sent = Wire.record(Wire.parse(self.calls[1].body or "{}")).script
		expect(sent):toEqual(code)
		expect(self.calls[1].url):toEqual "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/3/luau-execution-session-tasks"
		expect(outcome.status):toEqual "returned"
		expect(outcome.delivery):toEqual "answered"
		expect(outcome.runId):toEqual "boot-3"
		expect(outcome.state):toEqual "COMPLETE"
		expect(#outcome.results):toEqual(3)
		expect(outcome.results[1]):toEqual '{"booted":true,"placeVersion":3}'
		local decoded = Wire.record(outcome.values[1])
		expect(decoded.booted):toEqual(true)
		expect(decoded.placeVersion):toEqual(3)
		expect(outcome.values[2]):toEqual "plain text"
		expect(outcome.values[3]):toEqual(7)
		expect(outcome.logs):toEqual "boot ok\ncase done"
		expect((assert(outcome.handle)).binding):toEqual "caller"
	end)

	it("a failed, refused or timed-out task carries no results and a timeout reconciles", function()
		local failing = fake()
		failing.states = {
			answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR", message = "boom" } }),
		}
		local failed = OpenCloud.runTask(failing.options, { code = "error 'x'", runId = "boot-f" })
		expect(failed.status):toEqual "faulted"
		expect(failed.detail):toContain "SCRIPT_ERROR: boom"
		expect(#failed.results):toEqual(0)
		local refused = OpenCloud.runTask(fake().options, { code = "", runId = "boot-r" })
		expect(refused.status):toEqual "refused"
		expect(refused.delivery):toEqual "unsent"
		local slow = fake()
		slow.states = { answer(200, { path = PATH, state = "PROCESSING" }) }
		local waiting = OpenCloud.runTask(slow.options, { code = "return 1", runId = "boot-t" })
		expect(waiting.status):toEqual "timed_out"
		expect(#waiting.values):toEqual(0)
		local handle = assert(waiting.handle)
		slow.states = { complete { '{"ok":true}' } }
		local submits = count(slow, "submit")
		local reconciled = OpenCloud.reconcileTask(slow.options, handle)
		expect(reconciled.status):toEqual "returned"
		expect(Wire.record(reconciled.values[1]).ok):toEqual(true)
		expect(count(slow, "submit")):toEqual(submits)
		local foreign = table.clone(handle)
		foreign.placeId = "9"
		expect(OpenCloud.reconcileTask(slow.options, foreign).status):toEqual "refused"
	end)
end)

local INPUT_PATH = "universes/1/luau-execution-session-task-binary-inputs/abc"

describe("Open Cloud binary transfer", function()
	it("keeps API headers off both signed URLs and returns bytes beside regular values", function()
		local self = fake()
		local seen: { net.Metadata } = {}
		self.options.request = OpenCloud.transport {
			headers = function()
				return { ["x-api-key"] = SECRET }
			end,
			fetch = function(url: string, metadata: net.Metadata): net.Response
				table.insert(seen, metadata)
				local body = ""
				if url == "https://files/upload" then
					body = ""
				elseif url == "https://files/download" then
					body = "out\0"
				elseif url:find "binary%-inputs$" then
					body = Wire.encode { path = INPUT_PATH, uploadUri = "https://files/upload" }
				elseif url:find "tasks$" then
					body = Wire.encode { path = PATH, state = "QUEUED" }
				elseif url:find "logs$" then
					body = "{}"
				else
					body = Wire.encode {
						path = PATH,
						state = "COMPLETE",
						binaryOutputUri = "https://files/download",
						output = { results = { 123 } },
					}
				end
				return { ok = true, status = 200, headers = {}, body = body }
			end,
		}
		local path = OpenCloud.uploadInput(self.options, "in\0")
		expect(path):toEqual(INPUT_PATH)
		expect(Wire.record(Wire.parse(assert(seen[1].body))).size):toEqual(3)
		expect(seen[2].method):toEqual "PUT"
		expect(seen[2].body):toEqual "in\0"
		expect(assert(seen[2].headers)["Content-Type"]):toEqual "application/octet-stream"
		expect(assert(seen[2].headers)["x-api-key"]):toBeNil()
		local outcome = OpenCloud.runTask(self.options, {
			runId = "binary",
			code = "return result",
			binaryInput = path,
			enableBinaryOutput = true,
		})
		local submitted = Wire.record(Wire.parse(assert(seen[3].body)))
		expect(submitted.binaryInput):toEqual(path)
		expect(submitted.enableBinaryOutput):toEqual(true)
		expect(outcome.binaryOutput):toEqual "out\0"
		expect(outcome.values):toEqual { 123 }
		expect(assert(seen[5].headers)["x-api-key"]):toBeNil()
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
	return Lute.openCloud.bundleHost(self.options, {
		{ placeId = "2", versionId = "3" },
		{ placeId = "4", versionId = "5" },
	})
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
		local self = fake()
		local id = ""
		local run = bundled(self, function(call)
			if call.purpose == "submit" then
				id = runIdOf(call)
				return answer(200, { path = PATH, state = "QUEUED" })
			end
			local harness = Verify.createHarness { now = os.clock }
			harness:case("1/case", function()
				error "failed check"
			end)
			local report = harness:run {
				executor = "cloud",
				environment = {
					commit = "rev",
					runId = id,
					runner = "2",
					fixture = "1",
				},
			}
			return complete { Wire.encode(Channel.envelope(id, report)) }
		end)
		local batches: { Lute.CloudBatch } = {
			{
				commit = "rev",
				groups = {
					{
						id = "fixture",
						paths = { "sample.luau" },
						proof = {
							source = "sample",
							ids = "case",
							seconds = 1,
							bytes = 1,
						},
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
				expect(index):toBe(1)
				expect(assert(result.outcome.report).failed):toBe(1)
			end
		)
		expect(received):toBe(1)
		expect(results[1].outcome.runId):toBe "checks-1"
		expect(#results[1].attempts):toBe(1)
		expect(count(self, "upload")):toBe(1)
		expect(count(self, "submit")):toBe(1)
	end)
	it("keeps unresolved handles charged to their place and caps polls per minute", function()
		local self = fake()
		self.options.pollIntervalSeconds = 0.01
		self.options.pollSeconds = 1
		local polls: { number } = {}
		local run = bundled(self, function(call)
			if call.purpose == "poll" then
				table.insert(polls, self.clock.value)
			end
			return answer(200, { path = pathFor(call), state = "PROCESSING" })
		end)
		local pending = run(work(20))
		expect(#pending):toEqual(20)
		expect(pending[1].outcome.status):toEqual "timed_out"
		expect(polls[201] - polls[1] >= 60):toEqual(true)
		expect(pcall(run, work(1))):toEqual(false)
		expect(count(self, "submit")):toEqual(20)
	end)

	it("uploads once, rotates exact versions and shares the rolling budget across batches and calls", function()
		local self = fake()
		local id = ""
		local times: { number } = {}
		local places: { string } = {}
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
		expect(count(self, "input")):toEqual(1)
		expect(count(self, "upload")):toEqual(1)
		expect(count(self, "submit")):toEqual(6)
		expect(count(self, "logs")):toEqual(1)
		expect(places):toEqual { "2", "4", "2", "4", "2", "4" }
		expect(times):toEqual { 0, 0, 0, 0, 0, 60 }
		for index, result in results do
			expect(#result.attempts):toEqual(1)
			expect(result.outcome.runId):toEqual("r" .. index)
			expect(result.outcome.passed):toEqual(index ~= 3)
			expect(assert(result.outcome.report).total):toEqual(1)
		end
		expect(results[3].outcome.logs):toContain "case done"
		for _, sent in self.calls do
			if sent.purpose == "submit" then
				local body = Wire.record(Wire.parse(assert(sent.body)))
				expect(body.binaryInput):toEqual(INPUT_PATH)
				expect(body.timeout):toEqual "240s"
				expect(body.script):toContain "DeserializeInstancesAsync"
				expect(body.script):toContain "require(entry)"
				expect(body.script):toContain "shard"
			end
		end
		run(work(5))
		expect(times[11]):toEqual(120)
	end)

	it("backs off on 429 and 503, polls the same handle and replaces only an internal failure", function()
		local self = fake()
		local times: { number } = {}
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
		expect(#result.attempts):toEqual(2)
		expect(result.attempts[1].logs):toContain "case done"
		expect(result.outcome.passed):toEqual(true)
		expect(count(self, "upload")):toEqual(1)
	end)

	it("does not replay script faults, ambiguous delivery, other HTTP errors or foreign reports", function()
		for _, state in { "script", "ambiguous", "http", "foreign", "denied" } do
			local self = fake()
			local run = bundled(self, function(call)
				if state == "ambiguous" then
					return { status = "unanswered" }
				elseif state == "denied" then
					return answer(403, {})
				elseif call.purpose == "submit" then
					return answer(200, { path = PATH, state = "QUEUED" })
				elseif state == "http" then
					return answer(500, {})
				elseif state == "foreign" then
					return complete { report("foreign", "case", true) }
				end
				return answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR" } })
			end)
			expect(run(work(1))[1].outcome.status):toEqual "faulted"
			expect(count(self, "submit")):toEqual(1)
			expect(count(self, "poll") <= 1):toEqual(true)
		end
	end)

	it("rejects unsupported capabilities and duplicate IDs before a transfer", function()
		local self = fake()
		local run = bundled(self, self.submit)
		local input = work(2)
		input.batches[2].runId = "r1"
		expect(pcall(run, input)):toEqual(false)
		input = work(1)
		input.batches[1].requires = { "native-physics" }
		expect(pcall(run, input)):toEqual(false)
		expect(#self.calls):toEqual(0)
	end)
end)

return nil
