--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local temporary = require "./temporary"

local fs = require "@std/fs"
local json = require "@std/json"
local luau = require "@std/luau"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"

local Verify = require "../src/core"
local Shape = require "../src/core/shape"
local Lute = require "../src/lute"
local Files = require "../src/lute/files"
local sha256 = require "../src/lute/hash"
local Platform = require "../src/lute/platform"
local ProgressFile = require "../src/lute/progress-file"
local Attach = require "../src/lute/studio-attach"
local Detached = require "../src/lute/studio-detached"
local Mcp = require "../src/lute/studio-mcp"
local Reply = require "../src/lute/studio-reply"
local Wire = require "../src/lute/wire"
local Roblox = require "../src/roblox"
local Channel = require "../src/roblox/report-channel"
local StudioEngine = require "./studio-engine"

local function asString(value: unknown): string
	assert(type(value) == "string")
	return value
end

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

local PNG = "iVBORw0KGgp2ZXJpZnktZnJhbWU="
local ONE: { Lute.StudioInfo } = { { id = "studio-a", name = "Alpha" } }
local TWO: { Lute.StudioInfo } = { { id = "studio-a", name = "Alpha" }, { id = "studio-b", name = "Alpha" } }
local ACK_INPUT =
	"for _, f in game:GetService('ReplicatedStorage'):GetChildren() do f:SetAttribute('inputAck', f:GetAttribute('inputSequence')) end"

type Call = { tool: string, arguments: { [string]: unknown } }

type Fake = {
	transport: Lute.StudioTransport,
	calls: { Call },
	closes: number,
	playing: boolean,
	studios: { Lute.StudioInfo },
	hang: { [string]: boolean },
	silent: { [string]: boolean },
	failTool: { [string]: boolean },
	engine: (datamodel: string, code: string) -> string,
	sandbox: StudioEngine.Engine,
	gate: { open: boolean },
	lose: { [string]: boolean },
	requestSeconds: number?,
	calls_by_source: { string },
	console: ((runId: string, token: string) -> string)?,
	consoleLimit: number?,
	clock: { now: number },
	callCost: number,
}

local function frozen(): number
	return 0
end

local function allow(): Lute.StudioAuthorization
	return { ok = true, reason = nil }
end

local function text(value: string): unknown
	return { content = { { type = "text", text = value } } }
end

local function okReply(value: string?): Detached.Reply
	return { ok = true, text = value, lost = false, expired = false }
end

local function passingReport(runId: string, extra: number?): string
	local harness = Verify.createHarness { now = frozen }
	harness:case("attached" .. string.rep("n", extra or 0), function(context)
		context:expect(1):toBe(1)
	end)
	return Wire.encode(Channel.envelope(runId, harness:run { executor = "fake-engine" }))
end

local function fake(studios: { Lute.StudioInfo }): Fake
	local gate, clock = { open = false }, { now = 0 }
	local sandbox = StudioEngine.new {
		passingReport = passingReport,
		gate = gate,
		task = {
			spawn = task.spawn,
			wait = function(seconds: number?)
				task.wait()
				clock.now += seconds or 0
			end,
		},
	}
	local self: Fake = {
		transport = {
			call = function(): Mcp.Exchange
				return { status = "unsent", detail = "not wired" }
			end,
			close = function() end,
		},
		calls = {},
		closes = 0,
		playing = false,
		studios = studios,
		hang = {},
		silent = {},
		failTool = {},
		sandbox = sandbox,
		gate = gate,
		lose = {},
		calls_by_source = {},
		clock = clock,
		callCost = 0,
		engine = function(datamodel: string, code: string): string
			if string.find(code, '"VerifyRun', 1, true) ~= nil then
				local body = string.match(code, "publish%(pcall%(function%(%)\n(.-)\nend%)%)")
				local runId = if body ~= nil then string.match(body, 'local runId = "([^"]+)"') else nil
				if
					body ~= nil
					and runId ~= nil
					and string.find(body, "passingReport", 1, true) == nil
					and string.find(body, "gate.", 1, true) == nil
				then
					local start, finish = string.find(code, body, 1, true)
					code = string.sub(code, 1, assert(start) - 1)
						.. 'local runId = "'
						.. runId
						.. '"; return passingReport(runId)'
						.. string.sub(code, assert(finish) + 1)
				end
				return sandbox.run(datamodel, code)
			end
			if string.find(code, "passingReport", 1, true) ~= nil then
				return sandbox.run(datamodel, code)
			end
			local runId = string.match(code, 'local runId = "([^"]+)"')
			return if runId ~= nil then passingReport(runId) else datamodel .. ":" .. code
		end,
	}
	local released = false
	self.transport = {
		call = function(tool: string, argumentsJson: string, deadline: number): Mcp.Exchange
			released = false
			local arguments = Wire.record(Wire.parse(argumentsJson))
			table.insert(self.calls, { tool = tool, arguments = arguments })
			clock.now += self.callCost
			if self.hang[tool] then
				clock.now = deadline
				while not released do
					task.wait()
				end
				return { status = "unanswered", detail = "released" }
			end
			if self.silent[tool] then
				return { status = "unanswered", detail = "connection lost" }
			end
			if self.failTool[tool] then
				return {
					status = "answered",
					result = { isError = true, content = { { type = "text", text = "tool failed" } } },
				}
			end
			if tool == "list_roblox_studios" then
				return { status = "answered", result = text(json.serialize(assert { studios = self.studios })) }
			elseif tool == "execute_luau" then
				if self.lose.execute_luau then
					return { status = "unanswered", detail = "studio_mcp_exited", lost = true }
				end
				local code = arguments.code
				if
					code == Roblox.progressChannel.read
					or (type(code) == "string" and string.find(code, "local PROGRESS_TOKEN = ", 1, true))
				then
					local make, runId: string?, token: string? = self.console, nil, nil
					for index = #self.calls_by_source, 1, -1 do
						local source = self.calls_by_source[index]
						local foundToken = string.match(source, 'local progressToken = "([^"]+)"')
						local foundRun = string.match(source, 'local runId = "([^"]+)"')
						if foundToken ~= nil and foundRun ~= nil then
							token, runId = foundToken, foundRun
							break
						end
					end
					if make == nil or runId == nil or token == nil then
						return { status = "answered", result = text "[]" }
					end
					local rows = Wire.parse(make(runId, token))
					local native = StudioEngine.new {
						game = {
							GetService = function(_self: unknown, name: string): unknown
								return if name == "LogService"
									then {
										GetLogHistory = function()
											return rows
										end,
									}
									else {
										JSONEncode = function(_http: unknown, value: unknown): string
											return Wire.encode(value)
										end,
									}
							end,
						},
					}
					local output = native.run("Client", asString(code))
					return { status = "answered", result = text(string.sub(output, 1, self.consoleLimit or #output)) }
				end
				table.insert(self.calls_by_source, asString(code))
				local began = clock.now
				local output = self.engine(asString(arguments.datamodel_type), asString(code))
				if self.requestSeconds ~= nil and clock.now - began > self.requestSeconds then
					return { status = "answered", detail = '{"message":"Request timeout","code":-32603}' }
				end
				return { status = "answered", result = text(output) }
			elseif tool == "start_stop_play" then
				self.playing = arguments.is_start == true
				return { status = "answered", result = text "ok" }
			elseif tool == "user_keyboard_input" or tool == "user_mouse_input" then
				return { status = "answered", result = text "Success" }
			elseif tool == "screen_capture" then
				return {
					status = "answered",
					result = { content = { { type = "image", mimeType = "image/png", data = PNG } } },
				}
			end
			return { status = "unsent", detail = "unknown tool" }
		end,
		close = function()
			self.closes += 1
			released = true
		end,
	}
	return self
end

local function clockOf(self: Fake): () -> number
	return function(): number
		return self.clock.now
	end
end

local function attached(self: Fake, patch: ((Lute.StudioAttachOptions) -> ())?): Lute.StudioSession
	local options: Lute.StudioAttachOptions = {
		authorize = allow,
		studioId = "studio-a",
		transport = self.transport,
		callSeconds = 0.3,
		runSeconds = 5,
		cleanupSeconds = 1,
		now = clockOf(self),
	}
	if patch ~= nil then
		patch(options)
	end
	local session, refusal = Lute.studio.attach(options)
	assert(session ~= nil, refusal and refusal.detail or "attach failed")
	return session
end

local function countTool(self: Fake, name: string): number
	local count = 0
	for _, call in self.calls do
		if call.tool == name then
			count += 1
		end
	end
	return count
end

local function tools(self: Fake): { string }
	local names: { string } = {}
	for _, call in self.calls do
		table.insert(names, call.tool)
	end
	return names
end

type DetachedExtra = {
	execute: ((string, string, boolean?) -> Detached.Reply)?,
	input: ((string, unknown) -> Detached.Reply)?,
	pollSeconds: number?,
	runner: boolean?,
}

local function runDetached(
	engine: StudioEngine.Engine,
	datamodel: string,
	code: string,
	runId: string,
	extra: DetachedExtra?
): Detached.Outcome
	local opts: DetachedExtra = extra or {}
	return Detached.run {
		execute = opts.execute or function(model: string, source: string, _replaySafe: boolean?): Detached.Reply
			return okReply(engine.run(model, source))
		end,
		input = opts.input,
		datamodel = datamodel,
		code = code,
		runId = runId,
		pollSeconds = opts.pollSeconds,
		runner = opts.runner,
		deadline = 1,
		now = frozen,
	}
end

local function isServerService(server: boolean): { [string]: unknown }
	return {
		IsServer = function(_self: unknown): boolean
			return server
		end,
	}
end

local function waitless()
	return {
		spawn = function(_callback: () -> ()) end,
		wait = function(_seconds: number?): number
			return 100
		end,
	}
end

local function storage(children: { [string]: unknown }): { [string]: unknown }
	return {
		FindFirstChild = function(_self: unknown, name: string): unknown
			return children[name]
		end,
		WaitForChild = function(_self: unknown, name: string): unknown
			return children[name]
		end,
	}
end

describe("attach to an open Studio", function()
	it("runs checkpoints on the named local build and closes after a preparation error", function()
		local runner = require "../src/lute/studio-scenario"
		local self = fake(TWO)
		local replies: { [string]: string } = {
			["return tostring(game.PlaceId)"] = "0",
			["return game.Name"] = "gallery.rbxl",
			poll = '{"done":true}',
		}
		self.engine = function(_: string, code: string): string
			return replies[code] or error("unexpected source: " .. code)
		end
		local options: Lute.StudioAttachOptions =
			{ authorize = allow, studioId = "studio-b", transport = self.transport }
		local place = { placeId = "12", localFile = "gallery.rbxl" }
		local outcome, cleanup, metadata, id = runner.run(
			options,
			place,
			function(): (Lute.StudioCheckpointOptions, string)
				return {
					directory = "frames",
					poll = "poll",
					release = function()
						return "release"
					end,
				},
					"tour"
			end
		)
		assert(outcome.status == "done" and cleanup.acknowledged and metadata == "tour" and id == "studio-b")
		local previous = self.closes
		local ok = pcall(function()
			runner.run(options, place, function(): (Lute.StudioCheckpointOptions, string)
				error "prepare failed"
			end)
		end)
		assert(not ok and self.closes > previous and not self.playing)
	end)

	it("selects by id or predicate and refuses absent, ambiguous and implicit targets", function()
		local one, two = fake(ONE), fake(TWO)
		local matchAlpha = function(info: Lute.StudioInfo): boolean
			return info.name == "Alpha"
		end
		expect(attached(one).studio.id):toEqual "studio-a"
		local byMatch = Lute.studio.attach { authorize = allow, match = matchAlpha, transport = one.transport }
		expect(assert(byMatch).studio.id):toEqual "studio-a"

		local attachCases: { { opts: Lute.StudioAttachOptions, kind: string, count: number? } } = {
			{
				opts = { authorize = allow, studioId = "missing", transport = one.transport },
				kind = "absent",
				count = 1,
			},
			{
				opts = { authorize = allow, match = matchAlpha, transport = two.transport },
				kind = "ambiguous",
				count = 2,
			},
			{ opts = { authorize = allow, transport = one.transport }, kind = "invalid", count = nil },
		}
		for _, case in attachCases do
			local session, refusal = Lute.studio.attach(case.opts)
			expect(session):toBeNil()
			local denied = assert(refusal)
			expect(denied.kind):toEqual(case.kind)
			if case.count ~= nil then
				expect(#assert(denied.candidates)):toEqual(case.count)
			end
		end

		local unauthorized = Lute.chunk.load("local _, refusal = attach(options); return refusal", {
			environment = {
				attach = Lute.studio.attach,
				options = { studioId = "studio-a", transport = one.transport },
			},
		})()
		expect(Wire.record(unauthorized).kind):toEqual "invalid"
	end)

	it("sends nothing a refusing authorize hook has not approved and shows exact request bytes", function()
		local denied = fake(ONE)
		local session, refusal = Lute.studio.attach {
			authorize = function(): Lute.StudioAuthorization
				return { ok = false, reason = "not granted" }
			end,
			studioId = "studio-a",
			transport = denied.transport,
		}
		expect(session):toBeNil()
		expect(assert(refusal).kind):toEqual "refused"
		expect(#denied.calls):toEqual(0)

		local seen: { Lute.StudioRequest } = {}
		local self = fake(ONE)
		local session2 = attached(self, function(options)
			options.authorize = function(request: Lute.StudioRequest): Lute.StudioAuthorization
				table.insert(seen, request)
				return if request.tool == "execute_luau" then { ok = false, reason = "digest not granted" } else allow()
			end
		end)
		local response = session2.execute("Edit", "return 1")
		expect({ response.ok, response.refused, response.delivery, response.detail }):toEqual {
			false,
			true,
			"unsent",
			"digest not granted",
		}
		expect(tools(self)):toEqual { "list_roblox_studios" }
		local request = seen[#seen]
		expect(request.bytes):toEqual '{"name":"execute_luau","arguments":{"studio_id":"studio-a","datamodel_type":"Edit","code":"return 1"}}'
		expect(request.digest):toEqual(sha256(request.bytes))
		expect(request.studioId):toEqual "studio-a"
		expect(request.fields.code):toEqual "return 1"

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
		local session = attached(self)
		local before = #self.calls
		expect(session.call("execute_luau", '{"studio_id":"studio-b","datamodel_type":"Edit","code":"x"}').delivery):toEqual "unsent"
		expect(session.execute("Workspace", "x").delivery):toEqual "unsent"
		expect(session.call("execute_luau", "not json").delivery):toEqual "unsent"
		expect(#self.calls):toEqual(before)
	end)

	it("executes in Edit, Server and Client", function()
		local self = fake(ONE)
		local session = attached(self)
		local seen: { string } = {}
		for _, datamodel in { "Edit", "Server", "Client" } do
			local response = session.execute(datamodel, "return 7")
			expect({ response.ok, response.delivery, response.text }):toEqual {
				true,
				"answered",
				datamodel .. ":return 7",
			}
		end
		for _, call in self.calls do
			if call.tool == "execute_luau" then
				table.insert(seen, asString(call.arguments.datamodel_type))
			end
		end
		expect(seen):toEqual { "Edit", "Server", "Client" }
		self.failTool.execute_luau = true
		local failed = session.execute("Edit", "boom")
		expect({ failed.ok, failed.delivery, failed.detail }):toEqual { false, "answered", "tool failed" }
	end)

	it("waits for a datamodel that does not answer yet", function()
		local self = fake(ONE)
		local session = attached(self)
		self.failTool.execute_luau = true
		task.delay(0.4, function()
			self.failTool.execute_luau = false
		end)
		expect(session.ready("Client", 5).ok):toEqual(true)
		self.failTool.execute_luau, self.callCost = true, 0.1
		local before = #self.calls
		local absent = session.ready("Client", 0.25)
		expect(absent.ok):toEqual(false)
		expect(absent.detail):toEqual "tool failed"
		expect(#self.calls - before):toEqual(3)
	end)

	it("starts and stops play and restores the prior mode on close without closing Studio", function()
		local self = fake(ONE)
		local session = attached(self)
		expect(session.play(true).ok):toEqual(true)
		expect(self.playing):toEqual(true)
		local cleanup = session.close()
		expect({ cleanup.acknowledged, cleanup.restored, self.playing, self.closes }):toEqual { true, true, false, 1 }
		expect(session.close()):toBe(cleanup)
		for _, tool in tools(self) do
			expect(tool == "list_roblox_studios" or tool == "start_stop_play"):toEqual(true)
		end

		local playingStudio = fake(ONE)
		playingStudio.playing = true
		local resumed = attached(playingStudio, function(options)
			options.mode = "play"
		end)
		expect(resumed.play(false).ok):toEqual(true)
		expect(resumed.close().restored):toEqual(true)
		expect(playingStudio.playing):toEqual(true)

		local untouched = fake(ONE)
		expect(attached(untouched).close().acknowledged):toEqual(true)
		expect(tools(untouched)):toEqual { "list_roblox_studios" }
	end)

	it("reports a cleanup the consumer refused as unacknowledged", function()
		local self = fake(ONE)
		local session = attached(self, function(options)
			options.authorize = function(request: Lute.StudioRequest): Lute.StudioAuthorization
				return if request.tool == "start_stop_play" and request.fields.is_start == false
					then { ok = false, reason = "stop not granted" }
					else allow()
			end
		end)
		session.play(true)
		local cleanup = session.close()
		expect({ cleanup.acknowledged, cleanup.detail, self.closes }):toEqual { false, "stop not granted", 1 }
	end)

	it("ends a call at its deadline, never retries it and still cleans up", function()
		local self = fake(ONE)
		local session = attached(self)
		expect(session.play(true).ok):toEqual(true)
		self.hang.execute_luau = true
		local response = session.execute("Client", "while true do end")
		expect({ self.clock.now, response.ok, response.delivery, response.expired }):toEqual {
			0.3,
			false,
			"possibly_sent",
			true,
		}
		expect(self.closes >= 1):toEqual(true)
		expect(countTool(self, "execute_luau")):toEqual(1)
		self.hang.execute_luau = false
		expect(session.close().acknowledged):toEqual(true)
		expect(self.playing):toEqual(false)
	end)

	it("distinguishes an unanswered play start and still restores the mode", function()
		local self = fake(ONE)
		local session = attached(self)
		self.silent.start_stop_play = true
		expect(session.play(true).delivery):toEqual "possibly_sent"
		local count = #self.calls
		expect(session.capture().ok):toEqual(false)
		expect(#self.calls):toEqual(count)
		self.silent.start_stop_play = false
		expect(session.close().acknowledged):toEqual(true)
		expect(countTool(self, "start_stop_play")):toEqual(2)
	end)

	it("refuses a clock without the transport that shares it", function()
		local session, refusal = Lute.studio.attach { authorize = allow, studioId = "studio-a", now = frozen }
		expect(session):toBeNil()
		expect(assert(refusal).kind):toEqual "invalid"
	end)

	it("enforces the run deadline across calls but allows cleanup", function()
		local self = fake(ONE)
		local session = attached(self, function(options)
			options.runSeconds = 0.15
		end)
		expect(session.play(true).ok):toEqual(true)
		self.clock.now += 0.25
		local late = session.execute("Server", "return 1")
		expect({ late.delivery, late.expired }):toEqual { "unsent", true }
		expect(session.close().acknowledged):toEqual(true)
		expect(self.playing):toEqual(false)
	end)

	it("retrieves the ordinary run-bound report and rejects another run", function()
		local session = attached(fake(ONE))
		local result = session.report("Server", 'local runId = "run-1"; return 1', "run-1")
		expect(result.problem):toBeNil()
		expect(assert(result.report).passed):toEqual(1)
		local wrong = session.report("Server", 'local runId = "run-1"; return 1', "run-2")
		expect(wrong.report):toBeNil()
		expect(wrong.problem):toContain "identity"
		local foreign = session.report("Server", "return 'not a report'", "run-1")
		expect(foreign.report):toBeNil()
		expect(foreign.problem ~= nil):toBe(true)
	end)

	it("returns a report of any size in segments and a small one in one segment", function()
		local self = fake(ONE)
		local session = attached(self, function(options)
			options.callSeconds = 3
		end)
		local function segmentCalls(): number
			local count = 0
			for _, source in self.calls_by_source do
				if
					string.find(source, "local I,R=", 1, true) ~= nil
					or string.find(source, "local I = ", 1, true) ~= nil
				then
					count += 1
				end
			end
			return count
		end
		local small = session.report("Server", 'local runId = "run-1"; return passingReport(runId)', "run-1")
		expect(small.problem):toBeNil()
		expect(segmentCalls()):toEqual(1)
		local large = session.report("Server", 'local runId = "run-1"; return passingReport(runId, 250000)', "run-1")
		expect(large.problem):toBeNil()
		local size = #assert(large.response.text)
		expect(size > 250000):toBe(true)
		expect(segmentCalls()):toEqual(1 + math.ceil(size / Detached.SEGMENT_BYTES))
		expect(assert(large.report).passed):toEqual(1)
	end)

	it("terminates execution and publication failures with intact errors and owned cleanup", function()
		for _, failure in
			{
				{ code = 'error(string.rep("execution failure", 20))', needle = string.rep("execution failure", 20) },
				{
					code = 'local occupied = Instance.new("Folder") occupied.Name = "p1" occupied.Parent = RS:FindFirstChild(P) return "report"',
					needle = "Value",
				},
			}
		do
			local runs = 0
			local engine = StudioEngine.new {
				run = function()
					runs += 1
				end,
			}
			local outcome = runDetached(engine, "Server", "run() " .. failure.code, "failed-publication")
			expect(outcome.status):toBe "failed"
			expect(outcome.detail):toContain(failure.needle)
			expect(runs):toBe(1)
			expect(engine.run("Server", 'return #game:GetService("ReplicatedStorage"):GetChildren()')):toBe "0"
		end
	end)

	it("authorizes MCP input against the attached Studio and propagates refusal", function()
		for _, refused in { false, true } do
			local self, authorized = fake(ONE), 0
			local session = attached(self, function(options)
				options.authorize = function(request): Lute.StudioAuthorization
					if request.tool == "user_keyboard_input" then
						authorized += 1
						expect(request.fields.studio_id):toBe "studio-a"
						expect(request.fields.datamodel_type):toBe "Client"
						return { ok = not refused, reason = "input refused" }
					end
					return allow()
				end
			end)
			local result = session.report(
				"Client",
				"local runId = 'input-session'; studioInput():SendTextInput('once'); return passingReport(runId)",
				"input-session"
			)
			expect(authorized):toBe(1)
			if refused then
				expect(result.problem):toContain "input refused"
				self.sandbox.run("Client", ACK_INPUT)
			else
				expect(result.problem):toBeNil()
				expect(assert(result.report).passed):toBe(1)
			end
		end
	end)

	it("delivers ordered keyboard gamepad and pointer requests without HTTP", function()
		local noopConnect = {
			Connect = function()
				return { Disconnect = function() end }
			end,
		}
		local engine = StudioEngine.new({}, {
			UserInputService = { InputBegan = noopConnect, InputEnded = noopConnect },
			GuiService = {
				GetGuiInset = function()
					return { X = 4, Y = 8 }
				end,
			},
		})
		local requests: { string } = {}
		local outcome = runDetached(
			engine,
			"Client",
			"local first = studioInput() first:SendKey(true, {Name = 'DPadDown'}, false) first:SendKey(false, {Name = 'DPadDown'}, false) local second = studioInput() second:SendTextInput('hello') second:SendMousePosition({X = 20, Y = 40}) second:SendKey(true, {Name = 'A'}, false) second.close() second.close() return 'input done'",
			"input-run",
			{
				pollSeconds = 0.001,
				input = function(tool, actions): Detached.Reply
					table.insert(requests, tool .. ":" .. Wire.encode(actions))
					return okReply()
				end,
			}
		)
		expect({ outcome.status, outcome.text, #requests }):toEqual { "done", "input done", 6 }
		expect(requests[1]):toContain "user_keyboard_input:"
		expect(requests[1]):toContain "DPadDown"
		expect(requests[2]):toContain "keyUp"
		expect(requests[3]):toContain "hello"
		expect(requests[4]):toContain "user_mouse_input:"
		expect(requests[4]):toContain '"x":16'
		expect(requests[4]):toContain '"y":32'
		expect(requests[6]):toContain "keyUp"
	end)

	it("batches a timed key press so transport latency cannot extend the hold", function()
		local sent = 0
		local outcome = runDetached(
			StudioEngine.new {},
			"Client",
			"studioInput():PressKey({Name = 'Down'}, 0.05); return 'done'",
			"timed-input-batch",
			{
				pollSeconds = 0.001,
				input = function(tool, actions): Detached.Reply
					sent += 1
					expect(tool):toBe "user_keyboard_input"
					expect(actions):toEqual {
						{ action = "keyDown", key_code = "Down" },
						{ action = "wait", wait_time_ms = 50 },
						{ action = "keyUp", key_code = "Down" },
					}
					return okReply()
				end,
			}
		)
		expect({ outcome.status, sent }):toEqual { "done", 1 }
	end)

	it("serializes input adapters created before either adapter sends", function()
		local sent: { unknown } = {}
		local outcome = runDetached(
			StudioEngine.new {},
			"Client",
			"local first, second = studioInput(), studioInput(); first:SendTextInput('first'); second:SendTextInput('second'); return 'done'",
			"multiple-input-adapters",
			{
				pollSeconds = 0.001,
				input = function(_tool, actions): Detached.Reply
					table.insert(sent, actions)
					return okReply()
				end,
			}
		)
		expect({ outcome.status, #sent }):toEqual { "done", 2 }
		expect(Wire.encode(sent[1])):toContain "first"
		expect(Wire.encode(sent[2])):toContain "second"
	end)

	it("resumes a key sender on the engine event before the MCP round trip ends", function()
		local began: ((unknown) -> ())?, advanced, keyCode, sent = nil, false, { Name = "Down" }, 0
		local engine = StudioEngine.new({
			keyCode = keyCode,
			advance = function()
				advanced = true
			end,
		}, {
			UserInputService = {
				InputBegan = {
					Connect = function(_self: unknown, callback: (unknown) -> ())
						began = callback
						return { Disconnect = function() end }
					end,
				},
			},
		})
		local outcome = runDetached(
			engine,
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
		expect({ outcome.status, sent }):toEqual { "done", 1 }
	end)

	it("never replays input after delivery refusal reply loss or acknowledgement loss", function()
		for _, boundary in { "refused", "lost", "ack" } do
			local engine, sent = StudioEngine.new {}, 0
			local outcome = runDetached(
				engine,
				"Client",
				"studioInput():SendTextInput('once'); return 'done'",
				"input-" .. boundary,
				{
					pollSeconds = 0.001,
					execute = function(datamodel, code): Detached.Reply
						if boundary == "ack" and string.find(code, "SetAttribute('inputAck'", 1, true) then
							return { ok = false, lost = true, expired = false, detail = "ack lost" }
						end
						return okReply(engine.run(datamodel, code))
					end,
					input = function(): Detached.Reply
						sent += 1
						return { ok = boundary == "ack", lost = boundary == "lost", expired = false, detail = boundary }
					end,
				}
			)
			expect(outcome.status):toBe(if boundary == "refused" then "failed" else "session_lost")
			expect(outcome.detail):toContain "not be replayed"
			expect(sent):toBe(1)
			engine.run("Client", ACK_INPUT)
		end
	end)

	it("keeps multibyte text whole when it cuts a segment", function()
		local self = fake(ONE)
		local outcome =
			runDetached(self.sandbox, "Server", "return 'a' .. string.rep('\\226\\130\\172', 20000)", "run-1")
		expect(outcome.status):toEqual "done"
		expect(outcome.text):toEqual("a" .. string.rep("\226\130\172", 20000))
	end)

	it("raises a clear error when the server runner never receives its request", function()
		local engine = StudioEngine.new({
			task = {
				spawn = task.spawn,
				wait = function(seconds: number): number
					task.wait()
					return seconds
				end,
			},
			require = function(_module: unknown): unknown
				return nil
			end,
		}, { RunService = isServerService(true) })
		local ok, failure = pcall(engine.run, "Server", Detached.runnerSource "VerifyModules")
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain "was not delivered to the server"
	end)

	it("raises the delivery error on a client and reports it through the delivery channel", function()
		local reports: { string } = {}
		local channel = {
			FireServer = function(_self: unknown, reason: string, detail: string)
				table.insert(reports, reason .. "|" .. detail)
			end,
		}
		local engine = StudioEngine.new({ task = waitless() }, {
			RunService = isServerService(false),
			ReplicatedStorage = storage { VerifyDelivery = channel },
		})
		local ok, failure = pcall(engine.run, "Client", Detached.runnerSource "VerifyModules")
		local message = "Verify run request was not delivered to the client within 10 seconds"
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain(message)
		expect(reports):toEqual { "request_missing|" .. message }
	end)

	it("still raises on a client when the delivery channel is absent", function()
		local engine = StudioEngine.new({ task = waitless() }, {
			RunService = isServerService(false),
			ReplicatedStorage = storage {},
		})
		local ok, failure = pcall(engine.run, "Client", Detached.runnerSource "VerifyModules")
		expect(ok):toBe(false)
		expect(tostring(failure)):toContain "was not delivered to the client"
	end)

	local function runMultiplayer(triggerFailure: boolean): ({ unknown }, boolean)
		local ended: { unknown } = {}
		local handlers: { (unknown, unknown, unknown) -> () } = {}
		local createdChannel = false
		local engine = StudioEngine.new({
			task = waitless(),
			Instance = {
				new = function(class: string): unknown
					expect(class):toBe "RemoteEvent"
					createdChannel = true
					return {
						OnServerEvent = {
							Connect = function(_self: unknown, handler: (unknown, unknown, unknown) -> ())
								table.insert(handlers, handler)
							end,
						},
					}
				end,
			},
			require = function(_module: unknown): unknown
				return function(): string
					if triggerFailure then
						for _, handler in handlers do
							handler({ Name = "player-one" }, "request_missing", "no request for this client")
						end
					end
					return "finished"
				end
			end,
		}, {
			RunService = isServerService(true),
			HttpService = {
				JSONDecode = function(_self: unknown, _text: string): unknown
					return { context = "Multiplayer", runId = "run-1", progressToken = "token-1" }
				end,
			},
			StudioTestService = {
				EndTest = function(_self: unknown, result: unknown)
					table.insert(ended, result)
				end,
			},
			ReplicatedStorage = storage {
				VerifyRequest = {
					IsA = function(_self: unknown, class: string): boolean
						return class == "StringValue"
					end,
					Value = "{}",
				},
				VerifyModules = storage { VerifyRequest = storage {} },
			},
		})
		engine.run("Server", Detached.runnerSource "VerifyModules")
		return ended, createdChannel
	end

	it("ends a multiplayer run at once with the first client delivery report", function()
		local ended, created = runMultiplayer(true)
		expect(#ended):toBe(1)
		expect(Shape.record(ended[1], "end test result").error):toBe "client delivery failed: request_missing: no request for this client (player-one)"
		expect(created):toBe(true)
	end)

	it("keeps a normal multiplayer result when no client reports a delivery failure", function()
		local ended = runMultiplayer(false)
		expect(ended):toEqual { "finished" }
	end)

	it("reads a run that the place runner owns and ignores a request for another context", function()
		local function engineFor(runId: string, context: string): StudioEngine.Engine
			local request = Wire.parse(Detached.request(runId, context, "token-1"))
			local engine = StudioEngine.new({
				require = function(_module: unknown): unknown
					return luau.load(
						luau.compile(
							Detached.requestSource "assert(type(studioInput) == 'function'); return 'ran ' .. runId .. ' ' .. progressToken"
						),
						"=request-module",
						{ assert = assert, type = type }
					)()
				end,
			}, {
				RunService = isServerService(true),
				HttpService = {
					JSONEncode = function(_self: unknown, value: unknown): string
						return Wire.encode(value)
					end,
					JSONDecode = function(_self: unknown, _text: string): unknown
						return request
					end,
				},
			})
			engine.run(
				"Server",
				"local RS = game:GetService('ReplicatedStorage'); local root = Instance.new('Folder'); root.Name = 'VerifyModules'; root.Parent = RS; local module = Instance.new('Folder'); module.Name = 'VerifyRequest'; module.Parent = root; local holder = Instance.new('StringValue'); holder.Name = 'VerifyRequest'; holder.Value = string.rep('r', 40000); holder.Parent = RS"
			)
			engine.run("Server", Detached.runnerSource "VerifyModules")
			return engine
		end
		local engine, sent: { string } = engineFor("runner-1", "Server"), {}
		local outcome = runDetached(engine, "Server", "error('the runner owns the code')", "runner-1", {
			runner = true,
			execute = function(datamodel: string, code: string): Detached.Reply
				table.insert(sent, code)
				return okReply(engine.run(datamodel, code))
			end,
		})
		expect({ outcome.status, outcome.text }):toEqual { "done", "ran runner-1 token-1" }
		for _, code in sent do
			expect(string.find(code, "the runner owns the code", 1, true)):toBeNil()
		end
		local other = engineFor("runner-2", "Client")
		expect(
			other.run(
				"Server",
				"local n = 0; for _, child in game:GetService('ReplicatedStorage'):GetChildren() do if child.Name ~= 'VerifyModules' and child.Name ~= 'VerifyRequest' then n += 1 end end; return n"
			)
		):toBe "0"
	end)

	it("fails closed on a corrupted, missing, repeated or mismatched segment", function()
		for _, case in
			{
				{
					index = 2,
					pattern = '"payload":"x',
					repl = '"payload":"y',
					expected = "segment 2/3 failed its own digest check",
				},
				{
					index = 3,
					pattern = ',?"payload":"[^"]*"',
					repl = "",
					expected = "segment 3 of 3 is missing or malformed",
				},
				{
					index = 2,
					pattern = '"index":2',
					repl = '"index":1',
					expected = "requested segment 2 of 3 but the engine returned segment 1",
				},
				{
					index = 3,
					pattern = '"totalDigest":"%x+',
					repl = '"totalDigest":"00000000',
					expected = "whole payload's digest",
				},
			}
		do
			local self = fake(ONE)
			local base = self.engine
			self.engine = function(datamodel: string, code: string): string
				local reply = base(datamodel, code)
				local index = tonumber(string.match(code, "local I,R=(%d+)") or string.match(code, "local I = (%d+)"))
				return if index == case.index then (reply:gsub(case.pattern, case.repl, 1)) else reply
			end
			local session = attached(self, function(options)
				options.callSeconds = 2
			end)
			local result = session.report("Server", "return string.rep('x', 70000)", "run-1")
			expect(result.report):toBeNil()
			session.close()
			expect(result.problem or ""):toContain(case.expected)
		end
	end)

	it("completes a run that outlasts the request timeout of the MCP server", function()
		local self = fake(ONE)
		self.requestSeconds = 0.3
		local body = 'local runId = "run-1"; task.wait(0.9); return passingReport(runId)'
		local blocking = attached(self, function(options)
			options.callSeconds = 3
		end)
		local direct = blocking.execute("Server", body)
		expect(direct.ok):toBe(false)
		expect(direct.detail):toContain "Request timeout"
		local session = attached(self, function(options)
			options.callSeconds = 3
		end)
		local began = self.clock.now
		local result = session.report("Server", body, "run-1")
		expect(result.problem):toBeNil()
		expect(self.clock.now - began >= 0.9):toBe(true)
		expect(assert(result.report).passed):toEqual(1)
	end)

	it("times out at the caller deadline when the engine never completes", function(own, caseContext)
		local self = fake(ONE)
		own(function()
			self.gate.open = true
		end)
		local body = "while not gate.open do task.wait(0.02) end return 1"
		local session = attached(self, function(options)
			options.runSeconds = 1.2
		end)
		local result = session.report("Server", body, "run-1")
		expect(result.report):toBeNil()
		expect(result.response.expired):toBe(true)
		expect(result.problem):toContain "deadline"
		local outcome = Lute.studio.run {
			code = body,
			deadlineSeconds = 1.2,
			directory = temporary(caseContext, "verify-attach-tests-never"),
			attach = { authorize = allow, studioId = "studio-a", transport = self.transport, now = clockOf(self) },
		}
		expect(outcome.status):toEqual "timed_out"
	end)

	it("classifies a run that vanished or a lost session as session_lost", function(own)
		local self = fake(ONE)
		own(function()
			self.gate.open = true
		end)
		local session = attached(self, function(options)
			options.runSeconds = 3
		end)
		local engine, polls = self.engine, 0
		self.engine = function(datamodel: string, code: string): string
			polls += 1
			if polls == 3 then
				self.sandbox.clear "Server"
			end
			return engine(datamodel, code)
		end
		local gone = session.report("Server", "while not gate.open do task.wait() end return 1", "run-1")
		expect(gone.report):toBeNil()
		expect(gone.response.sessionLost):toBe(true)
		expect(gone.problem):toContain "session_lost"
		self.lose.execute_luau = true
		local lost = attached(self).report("Server", "return 1", "run-1")
		expect(lost.response.sessionLost):toBe(true)
		expect(lost.problem):toContain "did not start"
	end)

	it("targets the visible data model for captures across play transitions", function()
		local self = fake(ONE)
		local session = attached(self)
		local function check(expected: string, captureId: string?, argumentsJson: string?)
			local response = if argumentsJson ~= nil
				then session.capture { argumentsJson = argumentsJson }
				else session.capture()
			expect(response.ok):toEqual(true)
			local fields = self.calls[#self.calls].arguments
			expect({ fields.datamodel_type, fields.capture_id }):toEqual { expected, captureId or "verify-capture" }
		end
		check "Edit"
		expect(session.play(true).ok):toEqual(true)
		check "Client"
		check("Edit", "custom", '{"studio_id":"studio-a","datamodel_type":"Edit","capture_id":"custom"}')
		expect(session.play(false).ok):toEqual(true)
		check "Edit"
		expect(session.close().restored):toEqual(true)
	end)

	it("captures an image to a file", function(_, caseContext)
		local root = temporary(caseContext, "verify-attach-tests")
		local response = attached(fake(ONE)).capture { directory = root, stem = "view" }
		expect(response.ok):toEqual(true)
		local artifact = assert(response.artifact)
		expect(artifact.mediaType):toEqual "image/png"
		expect(fs.readFileToString(artifact.reference):sub(1, 8)):toEqual "\137PNG\r\n\26\n"
	end)

	it("preserves an existing capture when its replacement has mismatched bytes", function(_, context)
		local root = temporary(context, "capture-bytes")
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
		for _, pair in
			{
				{ "TWFu", "Man" },
				{ "TWE=", "Ma" },
				{ "TQ==", "M" },
				{ "iVBO\nRw0K\r\nGgo=", "\137PNG\r\n\26\n" },
				{ "", "" },
			}
		do
			expect(Reply.decodeBase64(pair[1])):toEqual(pair[2])
		end
		for _, bad in { "TWF", "T*Fu", "T=Fu" } do
			expect((pcall(Reply.decodeBase64, bad))):toEqual(false)
		end
	end)
end)

describe("one authored case, launched or attached", function()
	it("platform.run in studio host attaches, starts play, reports and stops", {
		timeoutSeconds = 600,
		run = function(_, caseContext)
			local self = fake(ONE)
			local result = Platform.run {
				host = "studio",
				entry = "examples/platform-entry.luau",
				output = temporary(caseContext, "verify-attach-tests"),
				deadlineSeconds = 5,
				context = "Client",
				finalCapture = true,
				attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
			}
			expect(result.report.passed):toEqual(1)
			expect(result.report.results[1].artifacts[1].mediaType):toEqual "image/png"
			expect(tools(self)):toEqual {
				"list_roblox_studios",
				"start_stop_play",
				"execute_luau",
				"execute_luau",
				"execute_luau",
				"execute_luau",
				"execute_luau",
				"execute_luau",
				"screen_capture",
				"start_stop_play",
			}
			expect({ self.calls[3].arguments.datamodel_type, self.calls[4].arguments.datamodel_type, self.playing }):toEqual {
				"Server",
				"Client",
				false,
			}
		end,
	})

	it("a hung attached run times out and still stops play", {
		timeoutSeconds = 600,
		run = function(_, caseContext)
			local self = fake(ONE)
			self.hang.execute_luau = true
			local outcome = Lute.studio.run {
				code = "return 1",
				deadlineSeconds = 0.4,
				directory = temporary(caseContext, "verify-attach-tests"),
				attach = {
					authorize = allow,
					studioId = "studio-a",
					transport = self.transport,
					callSeconds = 0.2,
					now = clockOf(self),
				},
			}
			expect({ outcome.status, self.playing, tools(self)[#tools(self)] }):toEqual {
				"timed_out",
				false,
				"start_stop_play",
			}
		end,
	})

	it("dispatches a two-client test through Edit and receives its server report", function()
		local self = fake(ONE)
		local result = Lute.studio.run {
			code = "return 1",
			players = 2,
			attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
		}
		expect({ result.status, self.playing }):toEqual { "returned", false }
		expect(string.match(table.concat(self.calls_by_source, "\n"), "ExecuteMultiplayerTestAsync%(2,%s*{}%)") ~= nil):toBe(
			true
		)
	end)

	it(
		"an attached run fails when the consumer refuses or the Studio is absent or a player count is invalid",
		function(_, caseContext)
			local self = fake(ONE)
			local dir = temporary(caseContext, "verify-attach-tests-refused")
			local refused = Lute.studio.run {
				code = "return 1",
				directory = dir,
				attach = {
					authorize = function(): Lute.StudioAuthorization
						return { ok = false, reason = "no grant" }
					end,
					studioId = "studio-a",
					transport = self.transport,
				},
			}
			expect(refused.status):toEqual "faulted"
			expect(refused.detail):toContain "no grant"
			expect(#self.calls):toEqual(0)
			expect(Lute.studio.run({
				code = "return 1",
				players = 9,
				attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
			}).status):toEqual "faulted"
			expect(Lute.studio.run({
				code = "return 1",
				directory = dir,
				attach = { authorize = allow, studioId = "gone", transport = self.transport },
			}).detail):toContain "absent"
		end
	)

	it("the Studio host attaches per batch with the same code builder", function(_, caseContext)
		local host = Lute.studio.host {
			attach = { authorize = allow, studioId = "studio-a", transport = fake(ONE).transport },
			capabilities = { "studio" },
			directory = temporary(caseContext, "verify-attach-tests"),
			codeForBatch = function(): string
				return "return 1"
			end,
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
		"  case $line in *die_now*) exit 0 ;; esac",
		"  case $line in *hold_reply*) continue ;; esac",
		"  case $line in",
		'    *list_roblox_studios*) printf \'{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"[{\\\\"id\\\\":\\\\"studio-a\\\\",\\\\"name\\\\":\\\\"A\\\\"}]"}]}}\\n\' "$id" ;;',
		'    *) printf \'{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"ok"}]}}\\n\' "$id" ;;',
		"  esac",
		"done",
	}, "\n")

	local ARGS = '{"studio_id":"studio-a"}'

	local function child(caseContext: Verify.Context): (string, string)
		local root = temporary(caseContext, "verify-mcp-exit-tests")
		if system.win32 then
			local launcher = root .. "/child.cmd"
			fs.writeStringToFile(
				launcher,
				('@"%s" run "%s" "%s"\r\n'):format(
					tostring(process.execPath()),
					Files.absolute "tests/programs/fake-mcp.luau",
					root
				)
			)
			return launcher, root
		end
		local script = root .. "/child.sh"
		fs.writeStringToFile(script, SCRIPT .. "\n")
		process.run { "chmod", "755", script }
		return script, root
	end

	local function childSession(caseContext: Verify.Context, subdir: string): (Lute.StudioSession, string)
		local script, root = child(caseContext)
		local session = attached(fake(ONE), function(options)
			options.transport = nil
			options.now = nil
			options.mcpExecutable = script
			options.directory = root .. "/" .. subdir
			options.callSeconds = 120
			options.runSeconds = 600
		end)
		caseContext:defer(function()
			session.close()
		end)
		return session, root
	end

	it("reopens a pipe with no reader without repeating its uncertain call", function(_, caseContext)
		local script, root = child(caseContext)
		local connection = Mcp.connect(script, root .. "/direct", os.clock() + 120)
		caseContext:defer(connection.close)
		expect(connection.callRaw("echo", "{}", os.clock() + 120).status):toBe "answered"
		local dying = connection.callRaw("die_now", "{}", os.clock() + 120)
		expect({ dying.status, dying.lost }):toEqual { "unanswered", true }
		expect(connection.callRaw("echo", "{}", os.clock() + 120).status):toBe "answered"
	end)

	it("reopens the session once and retries after the child exited", function(_, caseContext)
		local session = childSession(caseContext, "attach")
		expect(session.call("echo", ARGS).ok):toBe(true)
		local lost = session.call("die_now", ARGS)
		expect({ lost.ok, lost.sessionLost, lost.expired }):toEqual { false, true, false }
		expect(session.call("echo", ARGS).ok):toBe(true)
	end)

	it("reopens the session for the next call after a call passes its deadline", function(_, caseContext)
		local script, root = child(caseContext)
		local base, skipped = Attach.transport(script, root .. "/slow"), 0
		local transport = table.clone(base)
		transport.call = function(tool: string, arguments: string, deadline: number, replaySafe: boolean?): Mcp.Exchange
			if tool == "hold_reply" then
				task.defer(function()
					skipped += 120
				end)
			end
			return base.call(tool, arguments, deadline, replaySafe)
		end
		local session = attached(fake(ONE), function(options)
			options.transport = transport
			options.now = function(): number
				return os.clock() + skipped
			end
			options.callSeconds = 120
			options.runSeconds = 600
		end)
		caseContext:defer(function()
			session.close()
		end)
		expect(session.call("echo", ARGS).ok):toBe(true)
		local held, again = session.call("hold_reply", ARGS), session.call("echo", ARGS)
		session.close()
		expect({ held.ok, held.delivery, held.expired }):toEqual { false, "possibly_sent", true }
		expect(again.ok == true):toBeTrueWith(again.detail or "no detail")
	end)

	it("classifies a session that cannot be reopened as session_lost, not a deadline", function(_, caseContext)
		local session, root = childSession(caseContext, "lost")
		expect(session.call("echo", ARGS).ok):toBe(true)
		session.call("die_now", ARGS)
		fs.writeStringToFile(root .. "/broken", "")
		local response = session.call("echo", ARGS)
		expect({ response.ok, response.expired, response.delivery }):toEqual { false, false, "unsent" }
		expect(response.sessionLost == true):toBeTrueWith(response.detail or "no detail")
		expect(response.detail):toContain "session_lost"
	end)

	local function makeConsole(tamper: boolean?, onRunId: ((string) -> ())?): (runId: string, token: string) -> string
		return function(runId: string, token: string): string
			if onRunId ~= nil then
				onRunId(runId)
			end
			local lines: { unknown } = {}
			local publisher = Roblox.progressChannel.publisher(runId, token, function(message, context)
				table.insert(
					lines,
					{ message = message, loggerFullPath = Roblox.progressChannel.LOGGER, context = context }
				)
			end)
			publisher.publish("case-1", "server", "first", "started", nil)
			publisher.publish("case-1", "server", "first", "finished", "passed")
			if tamper then
				lines[2] = { loggerFullPath = Roblox.progressChannel.LOGGER, context = { token = token, event = {} } }
			end
			return Wire.encode(lines)
		end
	end

	it(
		"polls Logger history for structured progress during an attached run and writes it in order",
		function(_, caseContext)
			local self, seen: { string }, runIdSeen = fake(ONE), {}, ""
			self.console = makeConsole(false, function(runId)
				runIdSeen = runId
			end)
			local directory = temporary(caseContext, "verify-attach-progress-a")
			local file = directory .. "/progress.jsonl"
			local outcome = Lute.studio.run {
				code = "return 1",
				directory = directory,
				progressFile = file,
				attach = {
					authorize = function(request): Lute.StudioAuthorization
						table.insert(seen, request.tool)
						return allow()
					end,
					studioId = "studio-a",
					transport = self.transport,
				},
			}
			expect(outcome.status):toEqual "returned"
			expect(table.find(seen, "get_console_output")):toBeNil()
			local read, injected = false, false
			for _, call in self.calls do
				read = read or string.find(tostring(call.arguments.code), "local PROGRESS_TOKEN = ", 1, true) ~= nil
			end
			for _, source in self.calls_by_source do
				injected = injected or string.find(source, "local progressToken = ", 1, true) ~= nil
			end
			expect(table.find(seen, "execute_luau") ~= nil and read and injected):toBe(true)
			local events = ProgressFile.read(file, runIdSeen)
			expect({ #events, events[1].sequence, events[2].sequence, fs.exists(file .. ".diagnostics") }):toEqual {
				2,
				1,
				2,
				false,
			}
		end
	)

	it("drains long progress histories below the Studio output limit without losing events", function(_, caseContext)
		local self, runIdSeen = fake(ONE), ""
		self.consoleLimit = 100000
		self.console = function(runId: string, token: string): string
			runIdSeen = runId
			local rows: { unknown } = {}
			local publisher = Roblox.progressChannel.publisher(runId, token, function(_, context)
				table.insert(rows, { loggerFullPath = Roblox.progressChannel.LOGGER, context = context })
			end)
			for index = 1, 256 do
				local step = tostring(index) .. string.rep('long/quoted"/é/', 40)
				publisher.publish("case-1", "client", step, "started", nil)
				publisher.publish("case-1", "client", step, "finished", "passed")
			end
			return Wire.encode(rows)
		end
		local directory = temporary(caseContext, "verify-attach-progress-large")
		local file = directory .. "/progress.jsonl"
		expect(Lute.studio.run({
			code = "return 1",
			directory = directory,
			progressFile = file,
			attach = { authorize = allow, studioId = "studio-a", transport = self.transport },
		}).status):toEqual "returned"
		local events: { Verify.ProgressEvent } = if fs.exists(file) then ProgressFile.read(file, runIdSeen) else {}
		expect(#events):toBe(512)
		for index, event in events do
			expect(event.sequence):toBe(index)
		end
		expect(fs.exists(file .. ".diagnostics")):toBe(false)
	end)

	it(
		"surfaces rejected progress contexts and a refused history read without failing the run",
		function(_, caseContext)
			local tampered = fake(ONE)
			tampered.console = makeConsole(true)
			local first = temporary(caseContext, "verify-attach-progress-b")
			local file = first .. "/progress.jsonl"
			expect(Lute.studio.run({
				code = "return 1",
				directory = first,
				progressFile = file,
				attach = { authorize = allow, studioId = "studio-a", transport = tampered.transport },
			}).status):toEqual "returned"
			expect(fs.exists(file .. ".diagnostics")):toBe(true)

			local refused = fake(ONE)
			refused.console = tampered.console
			local second = temporary(caseContext, "verify-attach-progress-c")
			expect(Lute.studio.run({
				code = "return 1",
				directory = second,
				progressFile = second .. "/progress.jsonl",
				attach = {
					authorize = function(request): Lute.StudioAuthorization
						return {
							ok = string.find(tostring(request.fields.code), "local PROGRESS_TOKEN = ", 1, true) == nil,
							reason = "history reads are not granted",
						}
					end,
					studioId = "studio-a",
					transport = refused.transport,
				},
			}).status):toEqual "returned"
			expect(fs.readFileToString(second .. "/progress.jsonl.diagnostics")):toContain "history read"
		end
	)

	it("an attached run without a listener never reads the console or injects a token", function(_, caseContext)
		local self, seen: { string } = fake(ONE), {}
		expect(Lute.studio.run({
			code = "return 1",
			directory = temporary(caseContext, "verify-attach-progress-d"),
			attach = {
				authorize = function(request): Lute.StudioAuthorization
					table.insert(seen, request.tool)
					return allow()
				end,
				studioId = "studio-a",
				transport = self.transport,
			},
		}).status):toEqual "returned"
		expect(table.find(seen, "get_console_output")):toBeNil()
		for _, source in self.calls_by_source do
			expect((string.find(source, "progressToken", 1, true))):toBeNil()
		end
	end)
end)

return nil
