--!strict

local Test, Brief = require "./harness", require "./brief"
local asString, constant = Brief.asString, Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local fs, task = require "@std/fs", require "@std/task"
local Lute = require "../src/lute"
local sha256 = require "../src/lute/hash"
local Detached, Wire = require "../src/lute/studio-detached", require "../src/lute/wire"
local StudioEngine, SF = require "./studio-engine", require "./lib/studio-fake"
local ONE, TWO, ACK_INPUT = SF.ONE, SF.TWO, SF.ACK_INPUT
local allow, deny, frozen, okReply = SF.allow, SF.deny, SF.frozen, SF.okReply
local fake, attached, countTool, tools = SF.fake, SF.attached, SF.countTool, SF.tools
local runDetached = SF.runDetached

it("loads host helpers without importing unrelated transport implementations", function()
	local Chunk = require "../src/lute/chunk"
	local import: (string) -> unknown = require
	local blocked: { [string]: string } = {
		attachments = "./evidence-store",
		["open-cloud"] = "./studio-attach",
		["studio-identity"] = "./studio-mcp",
		["studio-reply"] = "./studio-mcp",
		studio = "./studio-mcp",
	}
	for name, unrelated in blocked do
		local module = Chunk.load(fs.readFileToString("src/lute/" .. name .. ".luau"), {
			environment = {
				require = function(path: string): unknown
					assert(path ~= unrelated, name .. " imported " .. path)
					return import(if path:sub(1, 1) == "@" then path else "../src/lute/" .. path)
				end,
			},
		})()
		expect(type(module)):toBe "table"
	end
end)

describe("attach to an open Studio", function()
	it("runs checkpoints on the named local build and closes after a preparation error", function()
		local runner, self = require "../src/lute/studio-scenario", fake(TWO)
		local replies: { [string]: string } =
			{ ["return tostring(game.PlaceId)"] = "0", ["return game.Name"] = "gallery.rbxl", poll = '{"done":true}' }
		self.engine = function(_: string, code: string): string
			return replies[code] or error("unexpected source: " .. code)
		end
		local opts: Lute.StudioAttachOptions = { authorize = allow, studioId = "studio-b", transport = self.transport }
		local place = { placeId = "12", localFile = "gallery.rbxl" }
		local outcome, cleanup, meta, id = runner.run(opts, place, function(): (Lute.StudioCheckpointOptions, string)
			return { directory = "frames", poll = "poll", release = constant "release" }, "tour"
		end)
		assert(outcome.status == "done" and cleanup.acknowledged and meta == "tour" and id == "studio-b")
		local prev = self.closes
		local ok = pcall(runner.run, opts, place, function(): (Lute.StudioCheckpointOptions, string)
			error "prepare failed"
		end)
		assert(not ok and self.closes > prev and not self.playing)
	end)

	it("selects by id or predicate and refuses absent, ambiguous and implicit targets", function()
		local one, two = fake(ONE), fake(TWO)
		local matchAlpha = function(info: Lute.StudioInfo): boolean
			return info.name == "Alpha"
		end
		expect(attached(one).studio.id):toEqual "studio-a"
		local matched = Lute.studio.attach { authorize = allow, match = matchAlpha, transport = one.transport }
		expect(assert(matched).studio.id):toEqual "studio-a"
		local cases: { { o: Lute.StudioAttachOptions, k: string, n: number? } } = {
			{ o = { authorize = allow, studioId = "missing", transport = one.transport }, k = "absent", n = 1 },
			{ o = { authorize = allow, match = matchAlpha, transport = two.transport }, k = "ambiguous", n = 2 },
			{ o = { authorize = allow, transport = one.transport }, k = "invalid" },
		}
		for _, c in cases do
			local sess, ref = Lute.studio.attach(c.o)
			expect({ sess, assert(ref).kind, if c.n then #assert(assert(ref).candidates) else nil }):toEqual {
				nil,
				c.k,
				c.n,
			}
		end
		local unauth = Lute.chunk.load("local _, r = attach(options); return r", {
			environment = {
				attach = Lute.studio.attach,
				options = { studioId = "studio-a", transport = one.transport },
			},
		})()
		expect(Wire.record(unauth).kind):toEqual "invalid"
	end)

	it("sends nothing a refusing authorize hook has not approved and shows exact request bytes", function()
		local denied, seen: { Lute.StudioRequest }, self = fake(ONE), {}, fake(ONE)
		local s1, r1 =
			Lute.studio.attach { authorize = deny "not granted", studioId = "studio-a", transport = denied.transport }
		expect({ s1, assert(r1).kind, #denied.calls }):toEqual { nil, "refused", 0 }
		local s2 = attached(self, function(o)
			o.authorize = function(req): Lute.StudioAuthorization
				table.insert(seen, req)
				return if req.tool == "execute_luau" then { ok = false, reason = "digest not granted" } else allow()
			end
		end)
		local r, req = s2.execute("Edit", "return 1"), seen[#seen]
		expect({ r.ok, r.refused, r.delivery, r.detail, tools(self) }):toEqual {
			false,
			true,
			"unsent",
			"digest not granted",
			{ "list_roblox_studios" },
		}
		expect({ req.bytes, req.digest, req.studioId, req.fields.code }):toEqual {
			'{"name":"execute_luau","arguments":{"studio_id":"studio-a","datamodel_type":"Edit","code":"return 1"}}',
			sha256(req.bytes),
			"studio-a",
			"return 1",
		}
		local _, raised = Lute.studio.attach {
			authorize = function(): Lute.StudioAuthorization
				error "policy broke"
			end,
			studioId = "studio-a",
			transport = self.transport,
		}
		expect(assert(raised).kind):toEqual "refused"
		expect(assert(raised).detail):toContain "policy broke"
	end)

	it("refuses a request aimed at another Studio or an unknown datamodel without sending", function()
		local self = fake(ONE)
		local s, before = attached(self), #self.calls
		expect({
			s.call("execute_luau", '{"studio_id":"studio-b","datamodel_type":"Edit","code":"x"}').delivery,
			s.execute("Workspace", "x").delivery,
			s.call("execute_luau", "not json").delivery,
			#self.calls,
		}):toEqual { "unsent", "unsent", "unsent", before }
	end)

	it("executes in Edit, Server and Client", function()
		local self, seen: { string } = fake(ONE), {}
		local s = attached(self)
		for _, m in { "Edit", "Server", "Client" } do
			local r = s.execute(m, "return 7")
			expect({ r.ok, r.delivery, r.text }):toEqual { true, "answered", m .. ":return 7" }
		end
		for _, call in self.calls do
			if call.tool == "execute_luau" then
				table.insert(seen, asString(call.arguments.datamodel_type))
			end
		end
		self.failTool.execute_luau = true
		local failed = s.execute("Edit", "boom")
		expect({ seen, failed.ok, failed.delivery, failed.detail }):toEqual {
			{ "Edit", "Server", "Client" },
			false,
			"answered",
			"tool failed",
		}
	end)

	it("waits for a datamodel that does not answer yet", function()
		local self = fake(ONE)
		local s = attached(self)
		self.failTool.execute_luau = true
		task.delay(0.4, function()
			self.failTool.execute_luau = false
		end)
		expect(s.ready("Client", 5).ok):toEqual(true)
		self.failTool.execute_luau, self.callCost = true, 0.1
		local before, absent = #self.calls, s.ready("Client", 0.25)
		expect({ absent.ok, absent.detail, #self.calls - before }):toEqual { false, "tool failed", 3 }
	end)

	it("starts and stops play and restores the prior mode on close without closing Studio", function()
		local self, ps, un = fake(ONE), fake(ONE), fake(ONE)
		local s = attached(self)
		expect({ s.play(true).ok, self.playing }):toEqual { true, true }
		local c = s.close()
		expect({ c.acknowledged, c.restored, self.playing, self.closes, s.close() == c }):toEqual {
			true,
			true,
			false,
			1,
			true,
		}
		for _, t in tools(self) do
			expect(t == "list_roblox_studios" or t == "start_stop_play"):toEqual(true)
		end
		ps.playing = true
		local res = attached(ps, function(o)
			o.mode = "play"
		end)
		expect({ res.play(false).ok, res.close().restored, ps.playing, attached(un).close().acknowledged, tools(un) }):toEqual {
			true,
			true,
			true,
			true,
			{ "list_roblox_studios" },
		}
	end)

	it("reports a cleanup the consumer refused as unacknowledged", function()
		local self = fake(ONE)
		local s = attached(self, function(o)
			o.authorize = function(req): Lute.StudioAuthorization
				return if req.tool == "start_stop_play" and req.fields.is_start == false
					then { ok = false, reason = "stop not granted" }
					else allow()
			end
		end)
		s.play(true)
		local c = s.close()
		expect({ c.acknowledged, c.detail, self.closes }):toEqual { false, "stop not granted", 1 }
	end)

	it("ends a call at its deadline, never retries it and still cleans up", function()
		local self = fake(ONE)
		local s = attached(self)
		expect(s.play(true).ok):toEqual(true)
		self.hang.execute_luau = true
		local r = s.execute("Client", "while true do end")
		expect({ self.clock.now, r.ok, r.delivery, r.expired, self.closes >= 1, countTool(self, "execute_luau") }):toEqual {
			0.3,
			false,
			"possibly_sent",
			true,
			true,
			1,
		}
		self.hang.execute_luau = false
		expect({ s.close().acknowledged, self.playing }):toEqual { true, false }
	end)

	it("distinguishes an unanswered play start and still restores the mode", function()
		local self = fake(ONE)
		local s = attached(self)
		self.silent.start_stop_play = true
		expect(s.play(true).delivery):toEqual "possibly_sent"
		local count = #self.calls
		expect({ s.capture().ok, #self.calls }):toEqual { false, count }
		self.silent.start_stop_play = false
		expect({ s.close().acknowledged, countTool(self, "start_stop_play") }):toEqual { true, 2 }
	end)

	it("refuses a clock without the transport that shares it", function()
		local s, ref = Lute.studio.attach { authorize = allow, studioId = "studio-a", now = frozen }
		expect({ s, assert(ref).kind }):toEqual { nil, "invalid" }
	end)

	it("enforces the run deadline across calls but allows cleanup", function()
		local self = fake(ONE)
		local s = attached(self, function(o)
			o.runSeconds = 0.15
		end)
		expect(s.play(true).ok):toEqual(true)
		self.clock.now += 0.25
		local late = s.execute("Server", "return 1")
		expect({ late.delivery, late.expired, s.close().acknowledged, self.playing }):toEqual {
			"unsent",
			true,
			true,
			false,
		}
	end)

	it("retrieves the ordinary run-bound report and rejects another run", function()
		local s = attached(fake(ONE))
		local ok = s.report("Server", 'local runId = "run-1"; return 1', "run-1")
		local wrong = s.report("Server", 'local runId = "run-1"; return 1', "run-2")
		local foreign = s.report("Server", "return 'not a report'", "run-1")
		expect({ ok.problem, assert(ok.report).passed, wrong.report, foreign.report, foreign.problem ~= nil }):toEqual {
			nil,
			1,
			nil,
			nil,
			true,
		}
		expect(wrong.problem):toContain "identity"
	end)

	it("returns a report of any size in segments and a small one in one segment", function()
		local self = fake(ONE)
		local s = attached(self, function(o)
			o.callSeconds = 3
		end)
		local function segs(): number
			local n = 0
			for _, src in self.calls_by_source do
				n += if src:find("local I,R=", 1, true) or src:find("local I = ", 1, true) then 1 else 0
			end
			return n
		end
		local small = s.report("Server", 'local runId = "run-1"; return passingReport(runId)', "run-1")
		expect({ small.problem, segs() }):toEqual { nil, 1 }
		local large = s.report("Server", 'local runId = "run-1"; return passingReport(runId, 250000)', "run-1")
		local sz = #assert(large.response.text)
		expect({ large.problem, sz > 250000, segs(), assert(large.report).passed }):toEqual {
			nil,
			true,
			1 + math.ceil(sz / Detached.SEGMENT_BYTES),
			1,
		}
	end)

	it("terminates execution and publication failures with intact errors and owned cleanup", function()
		for _, f in
			{
				{ 'error(string.rep("execution failure", 20))', string.rep("execution failure", 20) },
				{ 'local o=Instance.new("Folder") o.Name="p1" o.Parent=RS:FindFirstChild(P) return "report"', "Value" },
			}
		do
			local runs = 0
			local eng = StudioEngine.new {
				run = function()
					runs += 1
				end,
			}
			local out = runDetached(eng, "Server", "run() " .. f[1], "failed-publication")
			expect({ out.status, runs, eng.run("Server", 'return #game:GetService("ReplicatedStorage"):GetChildren()') }):toEqual {
				"failed",
				1,
				"0",
			}
			expect(out.detail):toContain(f[2])
		end
	end)

	it("authorizes MCP input against the attached Studio and propagates refusal", function()
		for _, refused in { false, true } do
			local self, auth = fake(ONE), 0
			local s = attached(self, function(o)
				o.authorize = function(req): Lute.StudioAuthorization
					if req.tool == "user_keyboard_input" then
						auth += 1
						expect({ req.fields.studio_id, req.fields.datamodel_type }):toEqual { "studio-a", "Client" }
						return { ok = not refused, reason = "input refused" }
					end
					return allow()
				end
			end)
			local res = s.report(
				"Client",
				"local runId='input-session'; studioInput():SendTextInput('once'); return passingReport(runId)",
				"input-session"
			)
			expect(auth):toBe(1)
			if refused then
				expect(res.problem):toContain "input refused"
				self.sandbox.run("Client", ACK_INPUT)
			else
				expect({ res.problem, assert(res.report).passed }):toEqual { nil, 1 }
			end
		end
	end)

	it("delivers ordered keyboard gamepad and pointer requests without HTTP", function()
		local noop = { Connect = constant { Disconnect = function() end } }
		local eng = StudioEngine.new({}, {
			UserInputService = { InputBegan = noop, InputEnded = noop },
			GuiService = { GetGuiInset = constant { X = 4, Y = 8 } },
		})
		local reqs: { string } = {}
		local out = runDetached(
			eng,
			"Client",
			"local first=studioInput() first:SendKey(true,{Name='DPadDown'},false) first:SendKey(false,{Name='DPadDown'},false) local second=studioInput() second:SendTextInput('hello') second:SendMousePosition({X=20,Y=40}) second:SendKey(true,{Name='A'},false) second.close() second.close() return 'input done'",
			"input-run",
			{
				pollSeconds = 0.001,
				input = function(t, a): Detached.Reply
					table.insert(reqs, t .. ":" .. Wire.encode(a))
					return okReply()
				end,
			}
		)
		expect({ out.status, out.text, #reqs }):toEqual { "done", "input done", 6 }
		for _, c in
			{
				{ i = 1, s = "user_keyboard_input:" },
				{ i = 1, s = "DPadDown" },
				{ i = 2, s = "keyUp" },
				{ i = 3, s = "hello" },
				{ i = 4, s = "user_mouse_input:" },
				{ i = 4, s = '"x":16' },
				{ i = 4, s = '"y":32' },
				{ i = 6, s = "keyUp" },
			}
		do
			expect(reqs[c.i]):toContain(c.s)
		end
	end)

	it("batches a timed key press so transport latency cannot extend the hold", function()
		local sent = 0
		local out = runDetached(
			StudioEngine.new {},
			"Client",
			"studioInput():PressKey({Name = 'Down'}, 0.05); return 'done'",
			"timed-input-batch",
			{
				pollSeconds = 0.001,
				input = function(tool, actions): Detached.Reply
					sent += 1
					expect({ tool, actions }):toEqual {
						"user_keyboard_input",
						{
							{ action = "keyDown", key_code = "Down" },
							{ action = "wait", wait_time_ms = 50 },
							{ action = "keyUp", key_code = "Down" },
						},
					}
					return okReply()
				end,
			}
		)
		expect({ out.status, sent }):toEqual { "done", 1 }
	end)

	it("serializes input adapters created before either adapter sends", function()
		local sent: { unknown } = {}
		local out = runDetached(
			StudioEngine.new {},
			"Client",
			"local first, second = studioInput(), studioInput(); first:SendTextInput('first'); second:SendTextInput('second'); return 'done'",
			"multiple-input-adapters",
			{
				pollSeconds = 0.001,
				input = function(_, a): Detached.Reply
					table.insert(sent, a)
					return okReply()
				end,
			}
		)
		expect({ out.status, #sent }):toEqual { "done", 2 }
		expect(Wire.encode(sent[1])):toContain "first"
		expect(Wire.encode(sent[2])):toContain "second"
	end)

	it("resumes a key sender on the engine event before the MCP round trip ends", function()
		local began: ((unknown) -> ())?, advanced, keyCode, sent = nil, false, { Name = "Down" }, 0
		local eng = StudioEngine.new({
			keyCode = keyCode,
			advance = function()
				advanced = true
			end,
		}, {
			UserInputService = {
				InputBegan = {
					Connect = function(_: unknown, cb: (unknown) -> ())
						began = cb
						return { Disconnect = function() end }
					end,
				},
			},
		})
		local out = runDetached(
			eng,
			"Client",
			"studioInput():SendKey(true, keyCode, false); advance(); return 'observed'",
			"observed-input",
			{
				input = function(): Detached.Reply
					sent += 1
					assert(began) { KeyCode = keyCode }
					for _ = 1, 10000 do
						if advanced then
							break
						end
						task.wait()
					end
					expect(advanced):toBe(true)
					return okReply()
				end,
			}
		)
		expect({ out.status, sent }):toEqual { "done", 1 }
	end)
end)

return nil
