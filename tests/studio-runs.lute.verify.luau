--!strict

local Test, Brief, temporary = require "./harness", require "./brief", require "./temporary"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local fs, luau, task = require "@std/fs", require "@std/luau", require "@std/task"
local Shape, Lute = require "../src/core/shape", require "../src/lute"
local Detached, Reply, Wire =
	require "../src/lute/studio-detached", require "../src/lute/studio-reply", require "../src/lute/wire"
local StudioEngine, SF = require "./studio-engine", require "./lib/studio-fake"
local ONE = SF.ONE
local ACK_INPUT = SF.ACK_INPUT
local allow, okReply = SF.allow, SF.okReply
local fake, attached, clockOf = SF.fake, SF.attached, SF.clockOf
local runDetached, isServerService, waitless, storage = SF.runDetached, SF.isServerService, SF.waitless, SF.storage

local function runMulti(fail: boolean): ({ unknown }, boolean)
	local ended: { unknown }, handlers: { (unknown, unknown, unknown) -> () }, created = {}, {}, false
	local eng = StudioEngine.new({
		task = waitless(),
		Instance = {
			new = function(c: string): unknown
				expect(c):toBe "RemoteEvent"
				created = true
				return {
					OnServerEvent = {
						Connect = function(_: unknown, h: (unknown, unknown, unknown) -> ())
							table.insert(handlers, h)
						end,
					},
				}
			end,
		},
		require = constant(function(): string
			if fail then
				for _, h in handlers do
					h({ Name = "player-one" }, "request_missing", "no request for this client")
				end
			end
			return "finished"
		end),
	}, {
		RunService = isServerService(true),
		HttpService = { JSONDecode = constant { context = "Multiplayer", runId = "run-1", progressToken = "token-1" } },
		StudioTestService = {
			EndTest = function(_: unknown, r: unknown)
				table.insert(ended, r)
			end,
		},
		ReplicatedStorage = storage {
			VerifyRequest = {
				IsA = function(_: unknown, c: string): boolean
					return c == "StringValue"
				end,
				Value = "{}",
			},
			VerifyModules = storage { VerifyRequest = storage {} },
		},
	})
	eng.run("Server", Detached.runnerSource "VerifyModules")
	return ended, created
end

describe("attach to an open Studio", function()
	it("never replays input after delivery refusal reply loss or acknowledgement loss", function()
		for _, b in { "refused", "lost", "ack" } do
			local eng, sent = StudioEngine.new {}, 0
			local out =
				runDetached(eng, "Client", "studioInput():SendTextInput('once'); return 'done'", "input-" .. b, {
					pollSeconds = 0.001,
					execute = function(m, c): Detached.Reply
						if b == "ack" and c:find("SetAttribute('inputAck'", 1, true) then
							return { ok = false, lost = true, expired = false, detail = "ack lost" }
						end
						return okReply(eng.run(m, c))
					end,
					input = function(): Detached.Reply
						sent += 1
						return { ok = b == "ack", lost = b == "lost", expired = false, detail = b }
					end,
				})
			expect({ out.status, sent }):toEqual { if b == "refused" then "failed" else "session_lost", 1 }
			expect(out.detail):toContain "not be replayed"
			eng.run("Client", ACK_INPUT)
		end
	end)

	it("keeps multibyte text whole when it cuts a segment", function()
		local out =
			runDetached(fake(ONE).sandbox, "Server", "return 'a' .. string.rep('\\226\\130\\172', 20000)", "run-1")
		expect({ out.status, out.text }):toEqual { "done", "a" .. string.rep("\226\130\172", 20000) }
	end)

	it("raises a clear error when the server runner never receives its request", function()
		local eng = StudioEngine.new({
			task = {
				spawn = task.spawn,
				wait = function(s: number): number
					task.wait()
					return s
				end,
			},
			require = constant(nil),
		}, { RunService = isServerService(true) })
		local ok, err = pcall(eng.run, "Server", Detached.runnerSource "VerifyModules")
		expect(ok):toBe(false)
		expect(tostring(err)):toContain "was not delivered to the server"
	end)

	it("raises the delivery error on a client and reports it through the delivery channel", function()
		local reports: { string } = {}
		local ch = {
			FireServer = function(_: unknown, r: string, d: string)
				table.insert(reports, r .. "|" .. d)
			end,
		}
		local eng = StudioEngine.new(
			{ task = waitless() },
			{ RunService = isServerService(false), ReplicatedStorage = storage { VerifyDelivery = ch } }
		)
		local ok, err = pcall(eng.run, "Client", Detached.runnerSource "VerifyModules")
		local msg = "Verify run request was not delivered to the client within 10 seconds"
		expect({ ok, reports }):toEqual { false, { "request_missing|" .. msg } }
		expect(tostring(err)):toContain(msg)
	end)

	it("still raises on a client when the delivery channel is absent", function()
		local eng = StudioEngine.new(
			{ task = waitless() },
			{ RunService = isServerService(false), ReplicatedStorage = storage {} }
		)
		local ok, err = pcall(eng.run, "Client", Detached.runnerSource "VerifyModules")
		expect(ok):toBe(false)
		expect(tostring(err)):toContain "was not delivered to the client"
	end)

	it("ends a multiplayer run at once with the first client delivery report", function()
		local ended, created = runMulti(true)
		expect({ #ended, Shape.record(ended[1], "end test result").error, created }):toEqual {
			1,
			"client delivery failed: request_missing: no request for this client (player-one)",
			true,
		}
	end)

	it("keeps a normal multiplayer result when no client reports a delivery failure", function()
		expect((runMulti(false))):toEqual { "finished" }
	end)

	it("reads a run that the place runner owns and ignores a request for another context", function()
		local function engineFor(runId: string, context: string): StudioEngine.Engine
			local req = Wire.parse(Detached.request(runId, context, "token-1"))
			local eng = StudioEngine.new({
				require = constant(
					luau.load(
						luau.compile(
							Detached.requestSource "assert(type(studioInput) == 'function'); return 'ran ' .. runId .. ' ' .. progressToken"
						),
						"=request-module",
						{ assert = assert, type = type }
					)()
				),
			}, {
				RunService = isServerService(true),
				HttpService = {
					JSONEncode = function(_: unknown, v: unknown): string
						return Wire.encode(v)
					end,
					JSONDecode = constant(req),
				},
			})
			eng.run(
				"Server",
				"local RS=game:GetService('ReplicatedStorage'); local r=Instance.new('Folder'); r.Name='VerifyModules'; r.Parent=RS; local m=Instance.new('Folder'); m.Name='VerifyRequest'; m.Parent=r; local h=Instance.new('StringValue'); h.Name='VerifyRequest'; h.Value=string.rep('r',40000); h.Parent=RS"
			)
			eng.run("Server", Detached.runnerSource "VerifyModules")
			return eng
		end
		local eng, sent: { string } = engineFor("runner-1", "Server"), {}
		local out = runDetached(eng, "Server", "error('the runner owns the code')", "runner-1", {
			runner = true,
			execute = function(m, c): Detached.Reply
				table.insert(sent, c)
				return okReply(eng.run(m, c))
			end,
		})
		expect({ out.status, out.text }):toEqual { "done", "ran runner-1 token-1" }
		for _, c in sent do
			expect(c:find("the runner owns the code", 1, true)):toBeNil()
		end
		expect(
			engineFor("runner-2", "Client").run(
				"Server",
				"local n=0; for _,c in game:GetService('ReplicatedStorage'):GetChildren() do if c.Name~='VerifyModules' and c.Name~='VerifyRequest' then n+=1 end end; return n"
			)
		):toBe "0"
	end)

	it("fails closed on a corrupted, missing, repeated or mismatched segment", function()
		local cases = {
			{ i = 2, p = '"payload":"x', r = '"payload":"y', e = "segment 2/3 failed its own digest check" },
			{ i = 3, p = ',?"payload":"[^"]*"', r = "", e = "segment 3 of 3 is missing or malformed" },
			{
				i = 2,
				p = '"index":2',
				r = '"index":1',
				e = "requested segment 2 of 3 but the engine returned segment 1",
			},
			{ i = 3, p = '"totalDigest":"%x+', r = '"totalDigest":"00000000', e = "whole payload's digest" },
		}
		for _, c in cases do
			local self = fake(ONE)
			local base = self.engine
			self.engine = function(m, code)
				local reply, idx = base(m, code), tonumber(code:match "local I,R=(%d+)" or code:match "local I = (%d+)")
				return if idx == c.i then (reply:gsub(c.p, c.r, 1)) else reply
			end
			local s = attached(self, function(o)
				o.callSeconds = 2
			end)
			local res = s.report("Server", "return string.rep('x', 70000)", "run-1")
			expect(res.report):toBeNil()
			s.close()
			expect(res.problem or ""):toContain(c.e)
		end
	end)

	it("completes a run that outlasts the request timeout of the MCP server", function()
		local self, body = fake(ONE), 'local runId = "run-1"; task.wait(0.9); return passingReport(runId)'
		self.requestSeconds = 0.3
		local direct = attached(self, function(o)
			o.callSeconds = 3
		end).execute("Server", body)
		expect(direct.ok):toBe(false)
		expect(direct.detail):toContain "Request timeout"
		local began, res =
			self.clock.now, attached(self, function(o)
				o.callSeconds = 3
			end).report("Server", body, "run-1")
		expect({ res.problem, self.clock.now - began >= 0.9, assert(res.report).passed }):toEqual { nil, true, 1 }
	end)

	it("times out at the caller deadline when the engine never completes", function(own, ctx)
		local self, body = fake(ONE), "while not gate.open do task.wait(0.02) end return 1"
		own(function()
			self.gate.open = true
		end)
		local res = attached(self, function(o)
			o.runSeconds = 1.2
		end).report("Server", body, "run-1")
		expect({ res.report, res.response.expired }):toEqual { nil, true }
		expect(res.problem):toContain "deadline"
		expect(Lute.studio.run({
			code = body,
			deadlineSeconds = 1.2,
			directory = temporary(ctx, "verify-attach-tests-never"),
			attach = { authorize = allow, studioId = "studio-a", transport = self.transport, now = clockOf(self) },
		}).status):toEqual "timed_out"
	end)

	it("classifies a run that vanished or a lost session as session_lost", function(own)
		local self = fake(ONE)
		own(function()
			self.gate.open = true
		end)
		local s, eng, polls = attached(self, function(o)
			o.runSeconds = 3
		end), self.engine, 0
		self.engine = function(m, c)
			polls += 1
			if polls == 3 then
				self.sandbox.clear "Server"
			end
			return eng(m, c)
		end
		local gone = s.report("Server", "while not gate.open do task.wait() end return 1", "run-1")
		expect({ gone.report, gone.response.sessionLost }):toEqual { nil, true }
		expect(gone.problem):toContain "session_lost"
		self.lose.execute_luau = true
		local lost = attached(self).report("Server", "return 1", "run-1")
		expect(lost.response.sessionLost):toBe(true)
		expect(lost.problem):toContain "did not start"
	end)

	it("targets the visible data model for captures across play transitions", function()
		local self = fake(ONE)
		local s = attached(self)
		local function chk(expected: string, id: string?, argsJson: string?)
			local r = if argsJson then s.capture { argumentsJson = argsJson } else s.capture()
			local f = self.calls[#self.calls].arguments
			expect({ r.ok, f.datamodel_type, f.capture_id }):toEqual { true, expected, id or "verify-capture" }
		end
		chk "Edit"
		expect(s.play(true).ok):toEqual(true)
		chk "Client"
		chk("Edit", "custom", '{"studio_id":"studio-a","datamodel_type":"Edit","capture_id":"custom"}')
		expect(s.play(false).ok):toEqual(true)
		chk "Edit"
		expect(s.close().restored):toEqual(true)
	end)

	it("captures an image to a file", function(_, ctx)
		local r = attached(fake(ONE)).capture { directory = temporary(ctx, "verify-attach-tests"), stem = "view" }
		local art = assert(r.artifact)
		expect({ r.ok, art.mediaType, fs.readFileToString(art.reference):sub(1, 8) }):toEqual {
			true,
			"image/png",
			"\137PNG\r\n\26\n",
		}
	end)

	it("preserves an existing capture when its replacement has mismatched bytes", function(_, ctx)
		local root = temporary(ctx, "capture-bytes")
		local path = root .. "/frame.png"
		fs.writeStringToFile(path, "previous")
		expect(function()
			Reply.saveCapture(
				{ content = { { type = "image", mimeType = "image/png", data = "YWJj" } } },
				root,
				"frame"
			)
		end):toThrow "capture bytes"
		expect(fs.readFileToString(path)):toBe "previous"
	end)

	it("decodes capture data in Luau for every padding length and refuses malformed data", function()
		for _, p in
			{
				{ "TWFu", "Man" },
				{ "TWE=", "Ma" },
				{ "TQ==", "M" },
				{ "iVBO\nRw0K\r\nGgo=", "\137PNG\r\n\26\n" },
				{ "", "" },
			}
		do
			expect(Reply.decodeBase64(p[1])):toEqual(p[2])
		end
		for _, bad in { "TWF", "T*Fu", "T=Fu" } do
			expect((pcall(Reply.decodeBase64, bad))):toEqual(false)
		end
	end)
end)

return nil
