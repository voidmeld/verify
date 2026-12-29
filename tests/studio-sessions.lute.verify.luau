--!strict

local Test, Brief, temporary = require "./harness", require "./brief", require "./temporary"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local fs, task = require "@std/fs", require "@std/task"
local Verify = require "../src/core"
local Lute = require "../src/lute"
local Platform, ProgressFile = require "../src/lute/platform", require "../src/lute/progress-file"
local Attach, Mcp, Wire =
	require "../src/lute/studio-attach", require "../src/lute/studio-mcp", require "../src/lute/wire"
local Roblox, SF = require "../src/roblox", require "./lib/studio-fake"
local ONE = SF.ONE
local allow, deny = SF.allow, SF.deny
local fake, attached, clockOf, tools = SF.fake, SF.attached, SF.clockOf, SF.tools

describe("one authored case, launched or attached", function()
	it("platform.run in studio host attaches, starts play, reports and stops", {
		timeoutSeconds = 600,
		run = function(_, ctx)
			local self = fake(ONE)
			local res = Platform.run {
				host = "studio",
				entry = "examples/platform-entry.luau",
				output = temporary(ctx, "verify-attach-tests"),
				deadlineSeconds = 5,
				context = "Client",
				finalCapture = true,
				attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
			}
			expect({
				res.report.passed,
				res.report.results[1].artifacts[1].mediaType,
				self.calls[3].arguments.datamodel_type,
				self.calls[4].arguments.datamodel_type,
				self.playing,
			}):toEqual { 1, "image/png", "Server", "Client", false }
			expect(tools(self)):toEqual(
				string.split(
					"list_roblox_studios,start_stop_play,execute_luau,execute_luau,execute_luau,execute_luau,execute_luau,execute_luau,screen_capture,start_stop_play",
					","
				)
			)
		end,
	})

	it("a hung attached run times out and still stops play", {
		timeoutSeconds = 600,
		run = function(_, ctx)
			local self = fake(ONE)
			self.hang.execute_luau = true
			local out = Lute.studio.run {
				code = "return 1",
				deadlineSeconds = 0.4,
				directory = temporary(ctx, "verify-attach-tests"),
				attach = {
					authorize = allow,
					studioId = "studio-a",
					transport = self.transport,
					callSeconds = 0.2,
					now = clockOf(self),
				},
			}
			expect({ out.status, self.playing, tools(self)[#tools(self)] }):toEqual {
				"timed_out",
				false,
				"start_stop_play",
			}
		end,
	})

	it("dispatches a two-client test through Edit and receives its server report", function()
		local self = fake(ONE)
		local res = Lute.studio.run {
			code = "return 1",
			players = 2,
			attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
		}
		expect({
			res.status,
			self.playing,
			table.concat(self.calls_by_source, "\n"):match "ExecuteMultiplayerTestAsync%(2,%s*{}%)" ~= nil,
		}):toEqual { "returned", false, true }
	end)

	it(
		"an attached run fails when the consumer refuses or the Studio is absent or a player count is invalid",
		function(_, ctx)
			local self, dir = fake(ONE), temporary(ctx, "verify-attach-tests-refused")
			local refused = Lute.studio.run {
				code = "return 1",
				directory = dir,
				attach = { authorize = deny "no grant", studioId = "studio-a", transport = self.transport },
			}
			expect({
				refused.status,
				#self.calls,
				Lute.studio.run({
					code = "return 1",
					players = 9,
					attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
				}).status,
			}):toEqual { "faulted", 0, "faulted" }
			expect(refused.detail):toContain "no grant"
			expect(Lute.studio.run({
				code = "return 1",
				directory = dir,
				attach = { authorize = allow, studioId = "gone", transport = self.transport },
			}).detail):toContain "absent"
		end
	)

	it("the Studio host attaches per batch with the same code builder", function(_, ctx)
		local host = Lute.studio.host {
			attach = { authorize = allow, studioId = "studio-a", transport = fake(ONE).transport },
			capabilities = { "studio" },
			directory = temporary(ctx, "verify-attach-tests"),
			codeForBatch = constant "return 1",
		}
		expect(host.runBatch({ id = "b", index = 1, units = {}, deadlineSeconds = 5 }).status):toEqual "returned"
	end)
end)

describe("a Studio MCP child that exits", function()
	local SCRIPT = table.concat({
		"#!/bin/sh",
		'[ -e "$(dirname "$0")/broken" ] && exit 0',
		"while IFS= read -r line; do",
		"  id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\\([0-9]*\\).*/\\1/p')",
		'  [ -n "$id" ] || continue',
		"  case $line in *die_now*) exit 0 ;; *hold_reply*) continue ;;",
		'    *list_roblox_studios*) printf \'{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"[{\\\\"id\\\\":\\\\"studio-a\\\\",\\\\"name\\\\":\\\\"A\\\\"}]"}]}}\\n\' "$id" ;;',
		'    *) printf \'{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"ok"}]}}\\n\' "$id" ;; esac',
		"done",
	}, "\n")

	local ARGS = '{"studio_id":"studio-a"}'

	local function child(ctx: Verify.Context): (string, string)
		local root = temporary(ctx, "verify-mcp-exit-tests")
		return SF.mcpChild(root, SCRIPT, "tests/programs/fake-mcp.luau"), root
	end

	local function childSession(ctx: Verify.Context, subdir: string): (Lute.StudioSession, string)
		local script, root = child(ctx)
		local s = attached(fake(ONE), function(o)
			o.transport, o.now, o.mcpExecutable, o.directory, o.callSeconds, o.runSeconds =
				nil, nil, script, root .. "/" .. subdir, 120, 600
		end)
		ctx:defer(function()
			s.close()
		end)
		return s, root
	end

	it("reopens a pipe with no reader without repeating its uncertain call", function(_, ctx)
		local script, root = child(ctx)
		local c = Mcp.connect(script, root .. "/direct", os.clock() + 120)
		ctx:defer(c.close)
		local dying = (function()
			expect(c.callRaw("echo", "{}", os.clock() + 120).status):toBe "answered"
			return c.callRaw("die_now", "{}", os.clock() + 120)
		end)()
		expect({ dying.status, dying.lost, c.callRaw("echo", "{}", os.clock() + 120).status }):toEqual {
			"unanswered",
			true,
			"answered",
		}
	end)

	it("reopens the session once and retries after the child exited", function(_, ctx)
		local s = childSession(ctx, "attach")
		expect(s.call("echo", ARGS).ok):toBe(true)
		local lost = s.call("die_now", ARGS)
		expect({ lost.ok, lost.sessionLost, lost.expired, s.call("echo", ARGS).ok }):toEqual { false, true, false, true }
	end)

	it("reopens the session for the next call after a call passes its deadline", function(_, ctx)
		local script, root = child(ctx)
		local base, skipped = Attach.transport(script, root .. "/slow"), 0
		local transport = table.clone(base)
		transport.call = function(tool, args, deadline, replaySafe): Mcp.Exchange
			if tool == "hold_reply" then
				task.defer(function()
					skipped += 120
				end)
			end
			return base.call(tool, args, deadline, replaySafe)
		end
		local s = attached(fake(ONE), function(o)
			o.transport, o.now, o.callSeconds, o.runSeconds =
				transport, function()
					return os.clock() + skipped
				end, 120, 600
		end)
		ctx:defer(function()
			s.close()
		end)
		expect(s.call("echo", ARGS).ok):toBe(true)
		local held, again = s.call("hold_reply", ARGS), s.call("echo", ARGS)
		s.close()
		expect({ held.ok, held.delivery, held.expired }):toEqual { false, "possibly_sent", true }
		expect(again.ok == true):toBeTrueWith(again.detail or "no detail")
	end)

	it("classifies a session that cannot be reopened as session_lost, not a deadline", function(_, ctx)
		local s, root = childSession(ctx, "lost")
		expect(s.call("echo", ARGS).ok):toBe(true)
		s.call("die_now", ARGS)
		fs.writeStringToFile(root .. "/broken", "")
		local r = s.call("echo", ARGS)
		expect({ r.ok, r.expired, r.delivery }):toEqual { false, false, "unsent" }
		expect(r.sessionLost == true):toBeTrueWith(r.detail or "no detail")
		expect(r.detail):toContain "session_lost"
	end)

	it("polls Logger history for structured progress during an attached run and writes it in order", function(_, ctx)
		local self, seen: { string }, runIdSeen, dir = fake(ONE), {}, "", temporary(ctx, "verify-attach-progress-a")
		local file = dir .. "/progress.jsonl"
		self.console = SF.makeConsole(false, function(id)
			runIdSeen = id
		end)
		local out = Lute.studio.run {
			code = "return 1",
			directory = dir,
			progressFile = file,
			attach = {
				authorize = function(req)
					table.insert(seen, req.tool)
					return allow()
				end,
				studioId = "studio-a",
				transport = self.transport,
			},
		}
		local read, injected = false, false
		for _, call in self.calls do
			read = read or tostring(call.arguments.code):find("local PROGRESS_TOKEN = ", 1, true) ~= nil
		end
		for _, src in self.calls_by_source do
			injected = injected or src:find("local progressToken = ", 1, true) ~= nil
		end
		local ev = ProgressFile.read(file, runIdSeen)
		expect({
			out.status,
			table.find(seen, "get_console_output"),
			table.find(seen, "execute_luau") ~= nil and read and injected,
			#ev,
			ev[1].sequence,
			ev[2].sequence,
			fs.exists(file .. ".diagnostics"),
		}):toEqual { "returned", nil, true, 2, 1, 2, false }
	end)

	it("drains long progress histories below the Studio output limit without losing events", function(_, ctx)
		local self, runIdSeen, dir = fake(ONE), "", temporary(ctx, "verify-attach-progress-large")
		local file = dir .. "/progress.jsonl"
		self.consoleLimit = 100000
		self.console = function(runId: string, token: string): string
			runIdSeen = runId
			local rows: { unknown } = {}
			local pub = Roblox.progressChannel.publisher(runId, token, function(_, c)
				table.insert(rows, { loggerFullPath = Roblox.progressChannel.LOGGER, context = c })
			end)
			for i = 1, 256 do
				local step = tostring(i) .. string.rep('long/quoted"/é/', 40)
				pub.publish("case-1", "client", step, "started", nil)
				pub.publish("case-1", "client", step, "finished", "passed")
			end
			return Wire.encode(rows)
		end
		expect(Lute.studio.run({
			code = "return 1",
			directory = dir,
			progressFile = file,
			attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
		}).status):toEqual "returned"
		local ev: { Verify.ProgressEvent } = if fs.exists(file) then ProgressFile.read(file, runIdSeen) else {}
		expect({ #ev, fs.exists(file .. ".diagnostics") }):toEqual { 512, false }
		for i, e in ev do
			expect(e.sequence):toBe(i)
		end
	end)

	it("surfaces rejected progress contexts and a refused history read without failing the run", function(_, ctx)
		local tampered, refused = fake(ONE), fake(ONE)
		tampered.console = SF.makeConsole(true)
		refused.console = tampered.console
		local first, second = temporary(ctx, "verify-attach-progress-b"), temporary(ctx, "verify-attach-progress-c")
		expect(Lute.studio.run({
			code = "return 1",
			directory = first,
			progressFile = first .. "/progress.jsonl",
			attach = { authorize = allow, studioId = "studio-a", transport = tampered.transport },
		}).status):toEqual "returned"
		expect(fs.exists(first .. "/progress.jsonl.diagnostics")):toBe(true)
		expect(Lute.studio.run({
			code = "return 1",
			directory = second,
			progressFile = second .. "/progress.jsonl",
			attach = {
				authorize = function(req): Lute.StudioAuthorization
					return {
						ok = tostring(req.fields.code):find("local PROGRESS_TOKEN = ", 1, true) == nil,
						reason = "history reads are not granted",
					}
				end,
				studioId = "studio-a",
				transport = refused.transport,
			},
		}).status):toEqual "returned"
		expect(fs.readFileToString(second .. "/progress.jsonl.diagnostics")):toContain "history read"
	end)

	it("an attached run without a listener never reads the console or injects a token", function(_, ctx)
		local self, seen: { string } = fake(ONE), {}
		expect(Lute.studio.run({
			code = "return 1",
			directory = temporary(ctx, "verify-attach-progress-d"),
			attach = {
				authorize = function(req)
					table.insert(seen, req.tool)
					return allow()
				end,
				studioId = "studio-a",
				transport = self.transport,
			},
		}).status):toEqual "returned"
		expect(table.find(seen, "get_console_output")):toBeNil()
		for _, src in self.calls_by_source do
			expect(src:find("progressToken", 1, true)):toBeNil()
		end
	end)
end)

return nil
