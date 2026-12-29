--!strict

local fs, json, process, system, task =
	require "@std/fs", require "@std/json", require "@std/process", require "@std/system", require "@std/task"
local Brief, StudioEngine = require "../brief", require "../studio-engine"
local Verify, Lute, Files = require "../../src/core", require "../../src/lute", require "../../src/lute/files"
local Detached, Wire = require "../../src/lute/studio-detached", require "../../src/lute/wire"
local Roblox, Channel = require "../../src/roblox", require "../../src/roblox/report-channel"
local asString, constant = Brief.asString, Brief.constant

export type Call = { tool: string, arguments: { [string]: unknown } }
export type DetachedExtra = {
	execute: ((string, string, boolean?) -> Detached.Reply)?,
	input: ((string, unknown) -> Detached.Reply)?,
	pollSeconds: number?,
	runner: boolean?,
}
export type Limits = { callSeconds: number?, runSeconds: number? }
type Proc = { pid: number, ppid: number, command: string }
type Flags = { [string]: boolean }
export type Fake = {
	transport: Lute.StudioTransport,
	calls: { Call },
	closes: number,
	playing: boolean,
	studios: { Lute.StudioInfo },
	hang: Flags,
	silent: Flags,
	failTool: Flags,
	engine: (string, string) -> string,
	sandbox: StudioEngine.Engine,
	gate: { open: boolean },
	lose: Flags,
	requestSeconds: number?,
	calls_by_source: { string },
	console: ((string, string) -> string)?,
	consoleLimit: number?,
	clock: { now: number },
	callCost: number,
}

local M = {}
local ONE: { Lute.StudioInfo } = { { id = "studio-a", name = "Alpha" } }
local TWO: { Lute.StudioInfo } = { { id = "studio-a", name = "Alpha" }, { id = "studio-b", name = "Alpha" } }
local OK_AUTH: Lute.StudioAuthorization = { ok = true, reason = nil }
local NOOP_EX: Lute.StudioExchange = { status = "unsent", detail = "not wired" }
M.PNG, M.ONE, M.TWO = "iVBORw0KGgp2ZXJpZnktZnJhbWU=", ONE, TWO
M.ACK_INPUT =
	"for _, f in game:GetService('ReplicatedStorage'):GetChildren() do f:SetAttribute('inputAck', f:GetAttribute('inputSequence')) end"
M.frozen, M.allow = constant(0), constant(OK_AUTH)
function M.deny(reason: string): (...unknown) -> Lute.StudioAuthorization
	local out: Lute.StudioAuthorization = { ok = false, reason = reason }
	return constant(out)
end
function M.text(v: string): unknown
	return { content = { { type = "text", text = v } } }
end
local function ans(r: unknown): Lute.StudioExchange
	return { status = "answered", result = r }
end
local function txt(v: string): Lute.StudioExchange
	return ans(M.text(v))
end
function M.okReply(v: string?): Detached.Reply
	return { ok = true, text = v, lost = false, expired = false }
end
function M.passingReport(runId: string, extra: number?): string
	local h = Verify.createHarness { now = M.frozen }
	h:case("attached" .. string.rep("n", extra or 0), function(ctx)
		ctx:expect(1):toBe(1)
	end)
	return Wire.encode(Channel.envelope(runId, h:run { executor = "fake-engine" }))
end
function M.historyReader(rows: { unknown }): StudioEngine.Engine
	local function encode(_http: unknown, v: unknown): string
		return Wire.encode(v)
	end
	return StudioEngine.new {
		game = {
			GetService = function(_s: unknown, name: string): unknown
				return if name == "LogService" then { GetLogHistory = constant(rows) } else { JSONEncode = encode }
			end,
		},
	}
end
function M.makeConsole(tamper: boolean?, onRunId: ((string) -> ())?): (string, string) -> string
	local logger = Roblox.progressChannel.LOGGER
	return function(runId: string, token: string): string
		if onRunId ~= nil then
			onRunId(runId)
		end
		local lines: { unknown } = {}
		local pub = Roblox.progressChannel.publisher(runId, token, function(msg, ctx)
			table.insert(lines, { message = msg, loggerFullPath = logger, context = ctx })
		end)
		pub.publish("case-1", "server", "first", "started", nil)
		pub.publish("case-1", "server", "first", "finished", "passed")
		if tamper then
			lines[2] = { loggerFullPath = logger, context = { token = token, event = {} } }
		end
		return Wire.encode(lines)
	end
end
function M.fake(studios: { Lute.StudioInfo }?): Fake
	local gate, clock, released = { open = false }, { now = 0 }, false
	local sandbox = StudioEngine.new {
		passingReport = M.passingReport,
		gate = gate,
		task = {
			spawn = task.spawn,
			wait = function(s: number?)
				task.wait()
				clock.now += s or 0
			end,
		},
	}
	local self: Fake = {
		transport = { call = constant(NOOP_EX), close = function() end },
		calls = {},
		closes = 0,
		playing = false,
		studios = studios or ONE,
		hang = {},
		silent = {},
		failTool = {},
		sandbox = sandbox,
		gate = gate,
		lose = {},
		calls_by_source = {},
		clock = clock,
		callCost = 0,
		engine = function(model: string, code: string): string
			if code:find('"VerifyRun', 1, true) then
				local body = code:match "publish%(pcall%(function%(%)\n(.-)\nend%)%)"
				local id = if body then body:match 'local runId = "([^"]+)"' else nil
				if body and id and not body:find("passingReport", 1, true) and not body:find("gate.", 1, true) then
					local s, f = code:find(body, 1, true)
					local rep = ('local runId = "%s"; return passingReport(runId)'):format(id)
					code = code:sub(1, assert(s) - 1) .. rep .. code:sub(assert(f) + 1)
				end
				return sandbox.run(model, code)
			elseif code:find("passingReport", 1, true) then
				return sandbox.run(model, code)
			end
			local id = code:match 'local runId = "([^"]+)"'
			return if id then M.passingReport(id) else model .. ":" .. code
		end,
	}
	self.transport = {
		call = function(tool: string, argsJson: string, deadline: number): Lute.StudioExchange
			released = false
			local args = Wire.record(Wire.parse(argsJson))
			table.insert(self.calls, { tool = tool, arguments = args })
			clock.now += self.callCost
			if self.hang[tool] then
				clock.now = deadline
				while not released do
					task.wait()
				end
				return { status = "unanswered", detail = "released" }
			elseif self.silent[tool] then
				return { status = "unanswered", detail = "connection lost" }
			elseif self.failTool[tool] then
				return ans { isError = true, content = { { type = "text", text = "tool failed" } } }
			elseif tool == "list_roblox_studios" then
				return txt(json.serialize(assert { studios = self.studios }))
			elseif tool == "execute_luau" then
				if self.lose.execute_luau then
					return { status = "unanswered", detail = "studio_mcp_exited", lost = true }
				end
				local code = args.code
				if
					code == Roblox.progressChannel.read
					or (type(code) == "string" and code:find("local PROGRESS_TOKEN = ", 1, true))
				then
					local make, id: string?, tok: string? = self.console, nil, nil
					for i = #self.calls_by_source, 1, -1 do
						local src = self.calls_by_source[i]
						local ft, fr = src:match 'local progressToken = "([^"]+)"', src:match 'local runId = "([^"]+)"'
						if ft and fr then
							tok, id = ft, fr
							break
						end
					end
					if not (make and id and tok) then
						return txt "[]"
					end
					local out = M.historyReader(Wire.array(Wire.parse(make(id, tok)))).run("Client", asString(code))
					return txt(out:sub(1, self.consoleLimit or #out))
				end
				table.insert(self.calls_by_source, asString(code))
				local began, out = clock.now, self.engine(asString(args.datamodel_type), asString(code))
				if self.requestSeconds ~= nil and clock.now - began > self.requestSeconds then
					return { status = "answered", detail = '{"message":"Request timeout","code":-32603}' }
				end
				return txt(out)
			elseif tool == "start_stop_play" then
				self.playing = args.is_start == true
				return txt "ok"
			elseif tool == "user_keyboard_input" or tool == "user_mouse_input" then
				return txt "Success"
			elseif tool == "screen_capture" then
				return ans { content = { { type = "image", mimeType = "image/png", data = M.PNG } } }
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
function M.clockOf(self: Fake): () -> number
	return function(): number
		return self.clock.now
	end
end
function M.attached(self: Fake, patch: (Limits | (Lute.StudioAttachOptions) -> ())?): Lute.StudioSession
	local opts: Lute.StudioAttachOptions = {
		authorize = M.allow,
		studioId = "studio-a",
		transport = self.transport,
		callSeconds = 0.3,
		runSeconds = 5,
		cleanupSeconds = 1,
		now = M.clockOf(self),
	}
	if type(patch) == "function" then
		patch(opts)
	elseif patch ~= nil then
		opts.callSeconds = patch.callSeconds or opts.callSeconds
		opts.runSeconds = patch.runSeconds or opts.runSeconds
	end
	local session, refusal = Lute.studio.attach(opts)
	assert(session ~= nil, refusal and refusal.detail or "attach failed")
	return session
end
function M.countTool(self: Fake, name: string): number
	local n = 0
	for _, call in self.calls do
		n += if call.tool == name then 1 else 0
	end
	return n
end
function M.tools(self: Fake): { string }
	local names: { string } = {}
	for _, call in self.calls do
		table.insert(names, call.tool)
	end
	return names
end
function M.runDetached(
	eng: StudioEngine.Engine,
	model: string,
	code: string,
	runId: string,
	extra: DetachedExtra?
): Detached.Outcome
	local opts: DetachedExtra = extra or {}
	local exec = opts.execute
		or function(m: string, src: string, _: boolean?): Detached.Reply
			return M.okReply(eng.run(m, src))
		end
	return Detached.run {
		execute = exec,
		input = opts.input,
		datamodel = model,
		code = code,
		runId = runId,
		pollSeconds = opts.pollSeconds,
		runner = opts.runner,
		deadline = 1,
		now = M.frozen,
	}
end
function M.isServerService(server: boolean): { [string]: unknown }
	return { IsServer = constant(server) }
end
function M.waitless()
	return { spawn = function(_: () -> ()) end, wait = constant(100) }
end
function M.storage(children: { [string]: unknown }): { [string]: unknown }
	local function find(_: unknown, name: string): unknown
		return children[name]
	end
	return { FindFirstChild = find, WaitForChild = find }
end
function M.mcpChild(root: string, script: string, winProgram: string?): string
	if system.win32 and winProgram ~= nil then
		local path = root .. "/child.cmd"
		fs.writeStringToFile(
			path,
			('@"%s" run "%s" "%s"\r\n'):format(tostring(process.execPath()), Files.absolute(winProgram), root)
		)
		return path
	end
	local path = root .. "/child.sh"
	fs.writeStringToFile(path, script .. "\n")
	process.run { "chmod", "755", path }
	return path
end
function M.procFake(initial: { Proc }, stubborn: { [number]: boolean }?, immortal: { [number]: boolean }?)
	local clock, procs, stub, imm = 0, table.clone(initial), stubborn or {}, immortal or {}
	local alive: { [number]: boolean }, signals: { string } = {}, {}
	for _, proc in procs do
		alive[proc.pid] = true
	end
	return {
		alive = alive,
		signals = signals,
		procs = procs,
		deps = {
			list = function(): { Proc }
				return table.clone(procs)
			end,
			signal = function(pid: number, name: "TERM" | "KILL")
				table.insert(signals, name .. ":" .. pid)
				if (name == "KILL" and not imm[pid]) or (name == "TERM" and not stub[pid]) then
					alive[pid] = false
					for i, proc in procs do
						if proc.pid == pid then
							table.remove(procs, i)
							break
						end
					end
				end
			end,
			wait = function(s: number)
				clock += s
			end,
			now = function(): number
				return clock
			end,
		},
	}
end

return M
