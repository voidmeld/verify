--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local system = require "@std/system"
local Attach = require "../src/lute/studio-attach"
local Mcp = require "../src/lute/studio-mcp"
local temporary = require "./temporary"

local SCRIPT = table.concat({
	"#!/bin/sh",
	[=[body='{"content":[{"type":"text","text":"[{\"id\":\"studio-a\",\"name\":\"Gallery\"}]"}]}']=],
	"while IFS= read -r line; do",
	"  case $line in",
	[=[    *'"id":'*)]=],
	[=[      id=${line#*'"id":'}; id=${id%%,*}]=],
	[=[      printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$body" ;;]=],
	"  esac",
	"  case $line in *stop_reading*) exec sleep 600 ;; esac",
	"  case $line in *exit_early*) head -c 1000 >/dev/null; exit 0 ;; esac",
	'  case $line in *leave_reader*) exec 3<&0; sleep 60 & echo $! >"$0.pid"; head -c 1000 >/dev/null; exit 0 ;; esac',
	"done",
}, "\n")
local LARGE = '{"code":"' .. string.rep("x", 400000) .. '"}'

local function childOf(root: string): string
	local script = root .. "/child.sh"
	fs.writeStringToFile(script, SCRIPT .. "\n")
	process.run { "chmod", "755", script }
	return script
end

local function open(root: string): Mcp.Connection
	return Mcp.connect(childOf(root), root .. "/child", math.huge)
end

local function soon(): number
	return os.clock() + 120
end

describe("a held write to the Studio MCP child", function()
	it("ends at once when the child exits, and the next call starts a new child", function(_, context)
		if system.win32 then
			return
		end
		local connection = open(temporary(context, "verify-mcp-writes"))
		local ready = connection.callRaw("exit_early", "{}", soon())
		local began = os.clock()
		local held = connection.callRaw("execute_luau", LARGE, soon())
		local waited = os.clock() - began
		local after = connection.callRaw("echo", "{}", soon())
		connection.close()
		expect(ready.status == "answered"):toBeTrueWith(ready.detail or ready.status)
		expect({ held.status, held.detail }):toEqual { "unanswered", Mcp.EXITED }
		expect(held.lost):toBe(true)
		expect(waited < 60):toBe(true)
		expect(after.status == "answered"):toBeTrueWith(after.detail or after.status)
	end)

	it("is possibly sent when the deadline cuts it off, and the next call starts a new child", function(_, context)
		if system.win32 then
			return
		end
		local connection = open(temporary(context, "verify-mcp-writes"))
		local ready = connection.callRaw("stop_reading", "{}", soon())
		local limit = 1
		local held = connection.callRaw("execute_luau", LARGE, os.clock() + limit)
		while held.status == "unsent" and limit < 60 do
			limit *= 2
			held = connection.callRaw("execute_luau", LARGE, os.clock() + limit)
		end
		local after = connection.callRaw("echo", "{}", soon())
		connection.close()
		expect(ready.status == "answered"):toBeTrueWith(ready.detail or ready.status)
		expect(held.status):toBe "unanswered"
		expect(held.lost):toBe(nil)
		expect(held.detail):toContain "the pipe write did not finish before the deadline"
		expect(after.status == "answered"):toBeTrueWith(after.detail or after.status)
	end)

	it("reports an exited child although another process keeps the write open until its deadline", function(_, context)
		if system.win32 then
			return
		end
		local root = temporary(context, "verify-mcp-orphan")
		local connection = open(root)
		context:defer(connection.close)
		local ready = connection.callRaw("leave_reader", "{}", soon())
		local held = connection.callRaw("execute_luau", LARGE, os.clock() + 5)
		process.run { "kill", "-KILL", (fs.readFileToString(root .. "/child.sh.pid"):gsub("%s", "")) }
		local after = connection.callRaw("echo", "{}", soon())
		expect(ready.status == "answered"):toBeTrueWith(ready.detail or ready.status)
		expect({ held.status, held.detail, held.lost }):toEqual { "unanswered", Mcp.EXITED, true }
		expect(after.status == "answered"):toBeTrueWith(after.detail or after.status)
	end)

	it("sends nothing after the deadline and keeps the child", function(_, context)
		if system.win32 then
			return
		end
		local root = temporary(context, "verify-mcp-deadline")
		local connection = open(root)
		context:defer(connection.close)
		expect(connection.callRaw("echo", "{}", soon()).status):toBe "answered"
		for _, left in { -1, 0.001 } do
			local late = connection.callRaw("exit_early", "{}", os.clock() + left)
			expect(late.status):toBe "unsent"
			expect(late.detail):toContain "deadline"
		end
		expect(connection.callRaw("echo", "{}", soon()).status):toBe "answered"
		expect(fs.exists(root .. "/child/reconnect-2")):toBe(false)
	end)

	it("reports a lost session, not an expired deadline, to the attached caller", function(_, context)
		if system.win32 then
			return
		end
		local root = temporary(context, "verify-mcp-lost")
		local session, refusal = Attach.attach {
			studioId = "studio-a",
			mcpExecutable = childOf(root),
			directory = root .. "/child",
			callSeconds = 120,
			runSeconds = 600,
			authorize = function(): Attach.Authorization
				return { ok = true }
			end,
		}
		local opened = assert(session, if refusal then refusal.detail else "attach failed")
		local ready = opened.execute("Edit", "return 'exit_early'")
		local held = opened.execute("Edit", LARGE)
		opened.close()
		expect(ready.ok):toBeTrueWith(ready.detail or ready.delivery)
		expect({ held.ok, held.delivery, held.sessionLost, held.expired }):toEqual {
			false,
			"possibly_sent",
			true,
			false,
		}
		expect(held.detail):toContain("session_lost: " .. Mcp.EXITED)
	end)

	it("is unsent when the pipe cannot be opened, so the call moves to a new child", function(_, context)
		if system.win32 then
			return
		end
		local root = temporary(context, "verify-mcp-unopened")
		local connection = open(root)
		local ready = connection.callRaw("echo", "{}", soon())
		fs.remove(root .. "/child/input")
		local after = connection.callRaw("echo", "{}", soon())
		connection.close()
		expect(ready.status == "answered"):toBeTrueWith(ready.detail or ready.status)
		expect(after.status == "answered"):toBeTrueWith(after.detail or after.status)
		expect(fs.exists(root .. "/child/reconnect-2/input")):toBe(true)
	end)
end)

return nil
