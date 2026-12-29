--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect, throws = Test.describe, Test.it, Test.expect, Brief.throws

local E = require "../src/agent-eval"
local Agy = require "../src/agent-eval/agy"
local F = require "./agent-eval-fakes"
local P = require("../src/lute").parse
local W = require "../src/lute/wire"

local enc, ln = F.json, F.line

local function step(at: number, idx: number, st: string, kind: string, x: { [string]: unknown }?): E.Line
	local body: { [string]: unknown } = { conversation_id = "conv-1", step_index = idx, state = st, step_type = kind }
	for k, v in x or {} do
		body[k] = v
	end
	return ln(at, { event = "step_update", step_update = body })
end

local function tool(at: number, idx: number, st: string, fn: string, dur: number?, out: string?, err: string?): E.Line
	local info: { [string]: unknown } =
		{ name = "call_mcp_tool", parameters = { ServerName = "studio", ToolName = fn } }
	if out ~= nil then
		info.output = out
	end
	if err ~= nil then
		info.error = { type = "runtime", message = err }
	end
	return step(at, idx, st, "tool", { tool_name = "call_mcp_tool", duration_seconds = dur, tool_info = info })
end

local function u(inp: number, out: number, think: number, cache: number, tot: number): { [string]: number }
	return {
		input_tokens = inp,
		output_tokens = out,
		thinking_tokens = think,
		cache_read_tokens = cache,
		total_tokens = tot,
	}
end

local function stream(): { E.Line }
	local init =
		'{"event":"init","conversation_id":"conv-1","init":{"model":"gemini-4-neon-medium","tools":["call_mcp_tool","read_file"]}}'
	local res = {
		conversation_id = "conv-1",
		status = "SUCCESS",
		response = "Checking Studio.\nAll done.",
		duration_seconds = 6.6,
		num_turns = 1,
		denied_actions = { { action = "command" } },
		usage = u(2500, 200, 110, 2100, 2700),
	}
	return {
		ln(0.5, init),
		step(0.6, 0, "DONE", "user_input"),
		step(
			2.0,
			1,
			"DONE",
			"agent_response",
			{ text_delta = "Checking Studio.", duration_seconds = 1.4, usage = u(2000, 120, 80, 0, 2120) }
		),
		tool(2.1, 2, "ACTIVE", "execute_luau"),
		tool(3.1, 2, "DONE", "execute_luau", 1.0, nil, "script error"),
		tool(4.0, 3, "DONE", "screen_capture", 0.5, "ok"),
		step(6.0, 4, "ACTIVE", "agent_response", { text_delta = "All " }),
		step(
			6.5,
			4,
			"DONE",
			"agent_response",
			{ text_delta = "done.", duration_seconds = 2.0, usage = u(500, 80, 30, 2100, 580) }
		),
		ln(6.6, { event = "result", result = res }),
	}
end

describe("agent evaluation Agy adapter", function()
	it("prepares an isolated workspace agent, MCP config, settings and CLI argv", function()
		local mem = F.memory()
		mem.files.makeDirectory "/w"
		local mcp = '{"mcpServers":{"studio":{"command":"studio-mcp","args":["--scope","a"],"env":{"STUDIO":"1"}}}}'
		local opts = {
			effort = "medium",
			agent = "studio-author",
			tools = {},
			printTimeout = "30m",
			arguments = { "--sandbox" },
		}
		local argv = E.adapters.agyPrepare(
			{ workspace = "/w", instructions = "Build in Studio only.", model = "gemini-4-neon-medium", options = opts },
			mcp,
			mem.files,
			enc,
			P
		)
		local expected = {
			"agy",
			"--input-format",
			"stream-json",
			"--output-format",
			"stream-json",
			"--model",
			"gemini-4-neon-medium",
			"--effort",
			"medium",
			"--agent",
			"studio-author",
			"--settings",
			"/w/.agy-eval-settings.json",
			"--disable-slash-commands",
			"--print-timeout",
			"30m",
			"--sandbox",
		}
		expect(argv):toEqual(expected)
		local md = mem.files.read "/w/.agents/agents/studio-author/agent.md"
		for _, s in { "name: studio-author", "tools: []", "commandExecutionPolicy: off", "Build in Studio only." } do
			expect(md):toContain(s)
		end
		local cfg = W.record(P(mem.files.read "/w/.agents/mcp_config.json"))
		local set = W.record(P(mem.files.read "/w/.agy-eval-settings.json"))
		local cmd = W.record(W.record(cfg.mcpServers).studio).command
		expect({ cmd, set.toolPermission, set.allowNonWorkspaceAccess }):toEqual { "studio-mcp", "always-proceed", false }
		local deny = { "command(*)", "write_file(*)", "read_file(*)", "read_url(*)", "execute_url(*)" }
		expect(W.record(set.permissions)):toEqual { allow = { "mcp(studio/*)" }, deny = deny }
	end)

	it("encodes a single-line stream-json user message", function()
		local raw = 'Line 1\n"Line 2"\t\\end'
		local out = E.adapters.agyUserMessage(raw)
		local body = out:sub(1, -2)
		local dec = W.record(P(body))
		expect({ out:sub(-1), body:find("\n", 1, true) == nil, dec.event, W.record(dec.message).content }):toEqual {
			"\n",
			true,
			"user",
			raw,
		}
	end)

	it("rejects disallowedTools and unknown options", function()
		local files = F.memory().files
		local a: Agy.Request = { workspace = "/w", disallowedTools = { "run_command" }, options = {} }
		local b: Agy.Request = { workspace = "/w", options = { sandbox = "read-only" } }
		throws("remove disallowedTools", Agy.prepare, a, nil, files, enc, P)
		throws('unknown field "sandbox"', Agy.prepare, b, nil, files, enc, P)
	end)

	it("parses agy stream-json events, canonical MCP tool names, timings and usage", function()
		local t = E.transcript.parseAgyStream(stream(), P)
		expect({ t.status, t.session, t.model, t.startupSeconds, t.durationSeconds }):toEqual {
			"success",
			"conv-1",
			"gemini-4-neon-medium",
			0.5,
			6.6,
		}
		expect({ t.toolCalls, t.toolErrors, t.permissionDenials, t.messages, t.turns, t.reportedTurns }):toEqual {
			2,
			1,
			1,
			2,
			2,
			1,
		}
		expect({ t.usageSource, E.transcript.total(t.usage), t.result, #t.turnLatencies, #t.turnIntervals }):toEqual {
			"result",
			4800,
			"All done.",
			2,
			2,
		}
		expect(t.toolNames):toEqual { mcp__studio__execute_luau = 1, mcp__studio__screen_capture = 1 }
		expect(t.usage):toEqual { input = 2500, cacheCreation = 0, cacheRead = 2100, output = 200 }
		expect(t.toolSeconds):toBeCloseTo(1.5)
		expect(t.turnLatencies[1]):toBeCloseTo(1.4)
		expect(t.turnLatencies[2]):toBeCloseTo(2.0)
		expect(t.turnIntervals[1]):toBeCloseTo(1.5)
		expect(t.turnIntervals[2]):toBeCloseTo(4.5)
	end)

	it("recovers cumulative step usage when interrupted before a result event", function()
		local lines = stream()
		table.remove(lines)
		local t = E.transcript.parseAgyStream(lines, P)
		expect({ t.status, t.usageSource, t.turns }):toEqual { "incomplete", "messages", 2 }
		expect(t.usage):toEqual { input = 2500, cacheCreation = 0, cacheRead = 2100, output = 200 }
	end)

	it("reports terminal error status and leaves untimed metrics unavailable", function()
		local err = '{"event":"result","result":{"status":"ERROR","error":"quota exceeded"}}'
		local t = E.transcript.parseAgyStream({ ln(nil, err), ln(nil, "not json") }, P)
		expect({ t.status, t.subtype, t.result, t.malformed, t.toolSeconds == nil, t.turnLatencies }):toEqual {
			"error",
			"error",
			"quota exceeded",
			1,
			true,
			{},
		}
	end)
end)

return nil
