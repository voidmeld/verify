--!strict

local fs = require "@std/fs"
local json = require "@std/json"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"
local Operations = require "../core/operations"
local Bounded = require "./bounded"
local Files = require "./files"
local Powershell = require "./powershell"
local Runtime = require "./runtime"
local Common = require "./studio-common"
local Reconnect = require "./studio-reconnect"
local Tail = require "./studio-tail"
local Wire = require "./wire"

export type Exchange = Reconnect.Exchange
export type Connection = {
	call: (name: string, arguments: { [string]: unknown }) -> unknown,
	callRaw: (name: string, argumentsJson: string, deadline: number, replaySafe: boolean?) -> Exchange,
	close: () -> (),
	reset: () -> (),
	alive: () -> boolean,
}

type Written = { status: "sent" | "unsent" | "uncertain", detail: string?, broken: boolean? }
type Pipe = { alive: () -> boolean, send: (line: string, limit: number) -> Written, close: () -> () }

local EXITED = "studio_mcp_exited"
local WRITE = '[ -p "$2" ] && [ -w "$2" ] && [ -r "$1" ] || exit 64; exec 3<>"$2" 4>"$2" 3<&-; exec cat "$1" >&4'
local META =
	'"_meta":{"io.modelcontextprotocol/protocolVersion":"2025-06-18","io.modelcontextprotocol/clientCapabilities":{}}'
local BRIDGE = [=[
$ErrorActionPreference='Stop';$d=$env:VERIFY_MCP_DIRECTORY
$i=New-Object System.Diagnostics.ProcessStartInfo;$i.FileName=$env:VERIFY_MCP_EXECUTABLE
$i.UseShellExecute=$false;$i.RedirectStandardInput=$true;$i.RedirectStandardOutput=$true;$i.RedirectStandardError=$true;$i.CreateNoWindow=$true
$c=[System.Diagnostics.Process]::Start($i);$sh=[System.IO.FileShare]::ReadWrite;$md=[System.IO.FileMode]::Create;$ac=[System.IO.FileAccess]::Write
$o=New-Object System.IO.FileStream((Join-Path $d 'output'),$md,$ac,$sh,1);$e=New-Object System.IO.FileStream((Join-Path $d 'errors'),$md,$ac,$sh,1)
$cp=[System.Threading.Tasks.Task[]]@($c.StandardOutput.BaseStream.CopyToAsync($o),$c.StandardError.BaseStream.CopyToAsync($e))
[System.IO.File]::WriteAllText((Join-Path $d 'pid'),[string]$c.Id);$si=$c.StandardInput.BaseStream;$n=1
try{while(-not $c.HasExited){$r=Join-Path $d ('request-{0}' -f $n);if([System.IO.File]::Exists($r)){$b=[System.IO.File]::ReadAllBytes($r);$si.Write($b,0,$b.Length);$si.Flush();[System.IO.File]::Delete($r);$n++}elseif([System.IO.File]::Exists((Join-Path $d 'close'))){break}else{Start-Sleep -Milliseconds 5}}}finally{if(-not $c.HasExited){try{[void](& taskkill.exe /T /F /PID $c.Id)}catch{}};if(-not $c.HasExited){$c.Kill()};[void]$c.WaitForExit(2000);[void][System.Threading.Tasks.Task]::WaitAll($cp,2000);$o.Dispose();$e.Dispose();[System.IO.File]::WriteAllText((Join-Path $d 'exited'),[string]$c.ExitCode)}
]=]

local function record(value: unknown): { [string]: unknown }
	assert(type(value) == "table", "Studio MCP returned a non-record")
	return Wire.record(value)
end

local function ex(status: "answered" | "unsent" | "unanswered", detail: string?, lost: boolean?): Exchange
	return { status = status, detail = detail, lost = lost }
end

local function posixPipe(exe: string, dir: string, out: string, err: string): Pipe
	local fifo, reqFile = dir .. "/input", dir .. "/request"
	local started = process.run {
		"sh",
		"-c",
		'mkfifo "$1" || exit 1; exec 3<>"$1"; "$2" <&3 >"$3" 2>"$4" & echo $!',
		"verify-mcp",
		fifo,
		exe,
		out,
		err,
	}
	assert(started.ok, started.stderr)
	local pid = assert(tonumber(string.match(started.stdout, "%d+")), "Studio MCP did not start")
	return {
		alive = function(): boolean
			return process.run({ "kill", "-0", tostring(pid) }).ok
		end,
		send = function(line: string, limit: number): Written
			fs.writeStringToFile(reqFile, line)
			local secs = math.min(limit - os.clock(), 3600)
			if secs <= 0 then
				return { status = "unsent", detail = "the deadline passed before the pipe write" }
			end
			local sent = Bounded.run({ "sh", "-c", WRITE, "verify-mcp-send", reqFile, fifo }, secs)
			if sent.unsupported then
				return { status = "unsent", detail = "no process group could be created for the pipe write" }
			elseif sent.timedOut then
				return { status = "uncertain", detail = "the pipe write did not finish before the deadline" }
			elseif sent.exitcode == 64 then
				return { status = "unsent", detail = "the request pipe cannot be opened", broken = true }
			elseif not sent.ok then
				local detail = if sent.stderr == "" then EXITED else EXITED .. ": " .. sent.stderr
				return { status = "uncertain", detail = detail, broken = true }
			end
			return { status = "sent" }
		end,
		close = function()
			process.run { "kill", "-KILL", tostring(pid) }
		end,
	}
end

local function windowsPipe(exe: string, dir: string, deadline: number): Pipe
	local pidPath, exitedPath = dir .. "/pid", dir .. "/exited"
	local bridge: { done: boolean, detail: string } = { done = false, detail = "" }
	task.spawn(function()
		local opts: Runtime.RunOptions = { env = { VERIFY_MCP_DIRECTORY = dir, VERIFY_MCP_EXECUTABLE = exe } }
		local ran, res = pcall(Runtime.process.run, Powershell.command(BRIDGE), opts)
		bridge.detail, bridge.done = if ran then res.stderr else tostring(res), true
	end)
	while not fs.exists(pidPath) and not bridge.done and os.clock() < deadline do
		task.wait(0.01)
	end
	local pid = if fs.exists(pidPath) then tonumber(fs.readFileToString(pidPath)) else nil
	if pid == nil then
		fs.writeStringToFile(dir .. "/close", "")
		error("Studio MCP did not start: " .. bridge.detail, 0)
	end
	local sent = 0
	local function alive(): boolean
		return not bridge.done and not fs.exists(exitedPath)
	end
	return {
		alive = alive,
		send = function(line: string, _: number): Written
			if not alive() then
				return { status = "unsent", detail = EXITED }
			end
			sent += 1
			local staged = ("%s/staged-%d"):format(dir, sent)
			fs.writeStringToFile(staged, line)
			fs.move(staged, ("%s/request-%d"):format(dir, sent))
			return { status = "sent" }
		end,
		close = function()
			fs.writeStringToFile(dir .. "/close", "")
			local limit = os.clock() + 3
			while not bridge.done and os.clock() < limit do
				task.wait(0.02)
			end
			if not bridge.done then
				process.run { "taskkill", "/T", "/F", "/PID", tostring(pid) }
			end
		end,
	}
end

local function connectOnce(exe: string, dir: string, deadline: number): Reconnect.Connection
	Files.ensureDirectory(dir)
	local out, err = dir .. "/output", dir .. "/errors"
	local pipe = if system.win32 then windowsPipe(exe, dir, deadline) else posixPipe(exe, dir, out, err)
	local closed, seq, tail = false, 0, Tail.create()
	local answers: { [number]: { [string]: unknown } } = {}
	local function alive(): boolean
		return not closed and pipe.alive()
	end
	local function close()
		if not closed then
			closed = true
			pipe.close()
		end
	end
	local function exchange(method: string, paramsJson: string, limit: number): Exchange
		if closed or not alive() then
			return ex("unsent", EXITED, true)
		elseif os.clock() >= limit then
			return ex("unsent", "Studio MCP deadline expired before " .. method)
		end
		seq += 1
		local id = seq
		local line = ('{"jsonrpc":"2.0","id":%d,"method":%s,"params":%s}\n'):format(
			id,
			json.serialize(method),
			paramsJson
		)
		local written = pipe.send(line, limit)
		if written.broken then
			close()
			return ex(if written.status == "unsent" then "unsent" else "unanswered", written.detail, true)
		elseif written.status == "uncertain" then
			local exited = not pipe.alive()
			close()
			return if exited then ex("unanswered", EXITED, true) else ex("unanswered", written.detail)
		elseif written.status == "unsent" then
			return ex("unsent", written.detail)
		end
		local checkedAt = os.clock()
		while os.clock() < limit and not closed do
			for _, text in Tail.lines(out, tail) do
				local fields = Common.parseRecord(text)
				if fields ~= nil and type(fields.id) == "number" then
					answers[fields.id] = fields
				end
			end
			local fields = answers[id]
			if fields ~= nil then
				answers[id] = nil
				return if fields.error ~= nil
					then ex("answered", Wire.encode(fields.error))
					else { status = "answered", result = fields.result }
			end
			if os.clock() - checkedAt >= 0.5 then
				checkedAt = os.clock()
				if not alive() then
					return ex("unanswered", EXITED, true)
				end
			end
			task.wait(0.05)
		end
		return ex("unanswered", "Studio MCP deadline expired for " .. method)
	end
	local ok, reason: unknown = pcall(function()
		local init = exchange(
			"initialize",
			'{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"verify","version":"1"},'
				.. META
				.. "}",
			deadline
		)
		assert(init.status == "answered" and init.detail == nil, init.detail or init.status)
		local notified = pipe.send('{"jsonrpc":"2.0","method":"notifications/initialized"}\n', deadline)
		assert(notified.status == "sent", notified.detail)
	end)
	if not ok then
		close()
		error(reason, 0)
	end
	return {
		close = close,
		alive = alive,
		callRaw = function(name: string, argsJson: string, limit: number): Exchange
			return exchange(
				"tools/call",
				('{"name":%s,"arguments":%s,%s}'):format(json.serialize(name), argsJson, META),
				limit
			)
		end,
	}
end

local function connect(exe: string, dir: string, deadline: number): Connection
	local gen = 0
	local rec = Reconnect.wrap(nil, {
		open = function(limit: number): Reconnect.Connection
			gen += 1
			return connectOnce(exe, if gen == 1 then dir else ("%s/reconnect-%d"):format(dir, gen), limit)
		end,
		now = os.clock,
		wait = Common.wait,
	})
	local function callRaw(name: string, argsJson: string, limit: number, replaySafe: boolean?): Exchange
		return rec.callRaw(name, argsJson, limit, replaySafe == true or name == "list_roblox_studios")
	end
	return {
		close = rec.close,
		reset = rec.reset,
		alive = rec.alive,
		callRaw = callRaw,
		call = function(name, arguments)
			local argsJson = if next(arguments) == nil then "{}" else Wire.encode(Operations.snapshot(arguments))
			local reply = callRaw(name, argsJson, deadline)
			assert(reply.status == "answered" and reply.detail == nil, reply.detail or reply.status)
			local result = record(reply.result)
			assert(result.isError ~= true, "Studio MCP tool failed: " .. Wire.encode(result))
			return result
		end,
	}
end

return { connect = connect, record = record, EXITED = EXITED }
