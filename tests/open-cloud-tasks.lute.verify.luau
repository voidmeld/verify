--!strict

local Test, Brief = require "./harness", require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local net = require "@std/net"
local Verify, Lute = require "../src/core", require "../src/lute"
local OpenCloud, Wire = require "../src/lute/open-cloud", require "../src/lute/wire"
local Channel, CF = require "../src/roblox/report-channel", require "./lib/cloud-fixture"
local PATH, SECRET, INPUT_PATH = CF.PATH, CF.SECRET, CF.INPUT_PATH
local answer, report, runIdOf, complete = CF.answer, CF.report, CF.runIdOf, CF.complete
local fake, count, makeCall, bundled, pathFor, work = CF.fake, CF.count, CF.makeCall, CF.bundled, CF.pathFor, CF.work

describe("Open Cloud published task and binary transfer", function()
	it("adds caller headers, redacts secrets on error and runs/reconciles published tasks", function()
		local seen: { { url: string, metadata: net.Metadata } }, asked: { Lute.OpenCloudCall } = {}, {}
		local request = OpenCloud.transport {
			headers = function(sent)
				table.insert(asked, sent)
				return { ["x-api-key"] = SECRET }
			end,
			fetch = function(url, metadata): net.Response
				table.insert(seen, { url = url, metadata = metadata })
				return { status = 200, body = "{}", headers = {}, ok = true }
			end,
		}
		local posted, polled = request(makeCall '{"script":"return 1"}', 10), request(makeCall(nil), 10)
		local first, headers = seen[1].metadata, assert(seen[1].metadata.headers)
		assert(
			posted.status == "answered"
				and posted.httpStatus == 200
				and posted.body == "{}"
				and first.method == "POST"
				and first.body == '{"script":"return 1"}'
				and headers["x-api-key"] == SECRET
				and headers["Content-Type"] == "application/json"
				and headers.Accept == "application/json"
		)
		assert(
			polled.status == "answered"
				and assert(seen[2].metadata.headers)["Content-Type"] == nil
				and #asked == 2
				and asked[2].purpose == "poll"
		)
		local raising = OpenCloud.transport {
			headers = constant { ["x-api-key"] = SECRET },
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
		local taskFake, failing, slow = fake(), fake(), fake()
		taskFake.states = { complete { '{"booted":true,"placeVersion":3}', "plain text", 7 } }
		local outcome = OpenCloud.runTask(taskFake.options, { code = "return 'task'", runId = "boot-3" })
		local decoded = Wire.record(outcome.values[1])
		assert(
			Wire.record(Wire.parse(taskFake.calls[1].body or "{}")).script == "return 'task'"
				and taskFake.calls[1].url
					== "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/3/luau-execution-session-tasks"
		)
		assert(
			outcome.status == "returned"
				and outcome.delivery == "answered"
				and outcome.runId == "boot-3"
				and outcome.state == "COMPLETE"
				and #outcome.results == 3
				and outcome.results[1] == '{"booted":true,"placeVersion":3}'
		)
		assert(
			decoded.booted == true
				and decoded.placeVersion == 3
				and outcome.values[2] == "plain text"
				and outcome.values[3] == 7
				and outcome.logs == "boot ok\ncase done"
				and assert(outcome.handle).binding == "caller"
		)
		failing.states =
			{ answer(200, { path = PATH, state = "FAILED", error = { code = "SCRIPT_ERROR", message = "boom" } }) }
		local failed = OpenCloud.runTask(failing.options, { code = "error 'x'", runId = "boot-f" })
		assert(failed.status == "faulted" and #failed.results == 0)
		expect(failed.detail):toContain "SCRIPT_ERROR: boom"
		local refused = OpenCloud.runTask(fake().options, { code = "", runId = "boot-r" })
		assert(refused.status == "refused" and refused.delivery == "unsent")
		slow.states = { answer(200, { path = PATH, state = "PROCESSING" }) }
		local waiting = OpenCloud.runTask(slow.options, { code = "return 1", runId = "boot-t" })
		assert(waiting.status == "timed_out" and #waiting.values == 0)
		local handle, submits = assert(waiting.handle), count(slow, "submit")
		slow.states = { complete { '{"ok":true}' } }
		local rec = OpenCloud.reconcileTask(slow.options, handle)
		assert(rec.status == "returned" and Wire.record(rec.values[1]).ok == true and count(slow, "submit") == submits)
		local foreign = table.clone(handle)
		foreign.placeId = "9"
		expect(OpenCloud.reconcileTask(slow.options, foreign).status):toEqual "refused"
	end)

	it("keeps API headers off both signed URLs and returns bytes beside regular values", function()
		local self, seen: { net.Metadata } = fake(), {}
		self.options.request = OpenCloud.transport {
			headers = constant { ["x-api-key"] = SECRET },
			fetch = function(url, metadata): net.Response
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
		assert(
			path == INPUT_PATH
				and Wire.record(Wire.parse(assert(seen[1].body))).size == 3
				and seen[2].method == "PUT"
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

describe("Open Cloud bundle host", function()
	it("delivers a failed check once with the batch identity and original verdict intact", function()
		local self, id, received = fake(), "", 0
		local run = bundled(self, function(call)
			if call.purpose == "submit" then
				id = runIdOf(call)
				return answer(200, { path = PATH, state = "QUEUED" })
			end
			local h = Verify.createHarness { now = os.clock }
			h:case("1/case", function()
				error "failed check"
			end)
			return complete {
				Wire.encode(Channel.envelope(
					id,
					h:run {
						executor = "cloud",
						environment = { commit = "rev", runId = id, runner = "2", fixture = "1" },
					}
				)),
			}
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
		local results = Lute.cloudChecks.dispatch(
			run,
			{ { placeId = "2", versionId = "3" } },
			"model",
			batches,
			"checks",
			function(index, res)
				received += 1
				assert(index == 1 and assert(res.outcome.report).failed == 1)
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
		local slow, polls: { number } = fake(), {}
		slow.options.pollIntervalSeconds, slow.options.pollSeconds = 0.01, 1
		local runSlow = bundled(slow, function(call)
			if call.purpose == "poll" then
				table.insert(polls, slow.clock.value)
			end
			return answer(200, { path = pathFor(call), state = "PROCESSING" })
		end)
		local pending = runSlow(work(20))
		assert(
			#pending == 20
				and pending[1].outcome.status == "timed_out"
				and polls[201] - polls[1] >= 60
				and not pcall(runSlow, work(1))
				and count(slow, "submit") == 20
		)
		local self, id, times: { number }, places: { string } = fake(), "", {}, {}
		local run = bundled(self, function(call)
			local p = pathFor(call)
			if call.purpose == "submit" then
				id = runIdOf(call)
				table.insert(times, self.clock.value)
				table.insert(places, call.placeId)
				return answer(200, { path = p, state = "QUEUED" })
			end
			return answer(
				200,
				{ path = p, state = "COMPLETE", output = { results = { report(id, "case", id ~= "r3") } } }
			)
		end)
		local results = run(work(6))
		assert(
			count(self, "input") == 1
				and count(self, "upload") == 1
				and count(self, "submit") == 6
				and count(self, "logs") == 1
		)
		expect({ places, times }):toEqual { { "2", "4", "2", "4", "2", "4" }, { 0, 0, 0, 0, 0, 60 } }
		for i, res in results do
			assert(
				#res.attempts == 1
					and res.outcome.runId == "r" .. i
					and res.outcome.passed == (i ~= 3)
					and assert(res.outcome.report).total == 1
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
		local res = run(work(1))[1]
		expect(times):toEqual { 0, 1, 3, 3, 4, 5, 5 }
		assert(#res.attempts == 2 and res.outcome.passed and count(self, "upload") == 1)
		expect(res.attempts[1].logs):toContain "case done"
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
			local out = runF(work(1))[1].outcome
			assert(
				out.status == "faulted"
					and count(f, "submit") == 1
					and (if state == "http" then count(f, "poll") == 6 else count(f, "poll") <= 1)
			)
		end
		local pollBlip, blipped, timed = fake(), false, work(1)
		timed.timeoutSeconds = 300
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
		local rec = runBlip(timed)[1]
		assert(
			rec.outcome.passed
				and count(pollBlip, "submit") == 1
				and count(pollBlip, "poll") == 2
				and Wire.record(Wire.parse(assert(pollBlip.calls[3].body))).timeout == "300s"
		)
		local vFake, dup, badCap, over = fake(), work(2), work(1), work(1)
		local runV = bundled(vFake, vFake.submit)
		dup.batches[2].runId, badCap.batches[1].requires, over.timeoutSeconds = "r1", { "native-physics" }, 301
		assert(not pcall(runV, dup) and not pcall(runV, badCap) and not pcall(runV, over) and #vFake.calls == 0)
	end)
end)

return nil
