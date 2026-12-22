--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local system = require "@std/system"
local Core = require "../src/core"
local Mcp = require "../src/lute/studio-mcp"
local temporary = require "./temporary"

local SCRIPT = table.concat({
	"#!/bin/sh",
	"while IFS= read -r line; do",
	"  case $line in",
	'    *\'"id":1,\'*) printf \'{"jsonrpc":"2.0","id":1,"result":{}}\\n\' ;;',
	'    *\'"id":2,\'*) printf \'{"jsonrpc":"2.0","id":2,"result":{"content":[]}}\\n\' ;;',
	"  esac",
	"  case $line in *stop_reading*) exec sleep 600 ;; esac",
	"  case $line in *exit_early*) head -c 1000 >/dev/null; exit 0 ;; esac",
	"done",
}, "\n")
local LARGE = '{"code":"' .. string.rep("x", 400000) .. '"}'

local function open(context: Core.Context): Mcp.Connection
	local root = temporary(context, "verify-mcp-writes")
	local script = root .. "/child.sh"
	fs.writeStringToFile(script, SCRIPT .. "\n")
	process.run { "chmod", "755", script }
	return Mcp.connect(script, root .. "/child", math.huge)
end

local function soon(): number
	return os.clock() + 120
end

describe("a held write to the Studio MCP child", function()
	it("ends at once when the child exits, and the next call starts a new child", function(_, context)
		if system.win32 then
			return
		end
		local connection = open(context)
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
		local connection = open(context)
		local ready = connection.callRaw("stop_reading", "{}", soon())
		local held = connection.callRaw("execute_luau", LARGE, os.clock() + 1)
		local after = connection.callRaw("echo", "{}", soon())
		connection.close()
		expect(ready.status == "answered"):toBeTrueWith(ready.detail or ready.status)
		expect(held.status):toBe "unanswered"
		expect(held.lost):toBe(nil)
		expect(held.detail):toContain "the pipe write did not finish before the deadline"
		expect(after.status == "answered"):toBeTrueWith(after.detail or after.status)
	end)
end)

return nil
