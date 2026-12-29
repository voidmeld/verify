--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect, throws = Test.describe, Test.it, Test.expect, Brief.throws

local E = require "../src/agent-eval"
local Codex = require "../src/agent-eval/codex"
local F = require "./agent-eval-fakes"
local has = require("./lib/record").has
local P = require("../src/lute").parse

local parse, ln = E.transcript.parseCodexStream, F.line

local function req(): Codex.Request
	return {
		workspace = "/w",
		instructions = 'Use "the guide".\nKeep\tit short.',
		model = "model-a",
		options = { effort = "medium", arguments = { "--approve-for-me" } },
	}
end

local function command(rest: { string }): { string }
	local argv = { "codex", "exec", "--json", "--skip-git-repo-check", "-C", "/w", "-m", "model-a" }
	return table.move(rest, 1, #rest, #argv + 1, argv)
end

local function item(at: number, phase: "started" | "completed", fields: string): E.Line
	return ln(at, ('{"type":"item.%s","item":{%s}}'):format(phase, fields))
end

local function stream(): { E.Line }
	local usage = '{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":100,'
		.. '"output_tokens":50,"reasoning_output_tokens":20}'
	local shell = '"id":"item_1","type":"command_execution","command":"ls",'
	local search = '"id":"item_3","type":"mcp_tool_call","server":"docs","tool":"search",'
	return {
		ln(0.4, '{"type":"thread.started","thread_id":"thread-1"}'),
		ln(0.5, '{"type":"turn.started"}'),
		item(2, "completed", '"id":"item_0","type":"agent_message","text":"Looking."'),
		item(2.1, "started", shell .. '"status":"in_progress"'),
		item(3.1, "completed", shell .. '"exit_code":2,"status":"failed"'),
		item(5, "completed", '"id":"item_2","type":"file_change","changes":[],"status":"completed"'),
		item(6, "started", search .. '"status":"in_progress"'),
		item(6.5, "completed", search .. '"status":"completed"'),
		item(8, "completed", '"id":"item_4","type":"agent_message","text":"Done."'),
		ln(8.2, '{"type":"turn.completed","usage":' .. usage .. "}"),
	}
end
describe("agent evaluation Codex adapter", function()
	it("builds the Codex command with the instructions as a TOML string", function()
		local expected = command {
			"--ephemeral",
			"-c",
			'model_reasoning_effort="medium"',
			"-c",
			'developer_instructions="Use \\"the guide\\".\\nKeep\\tit short."',
			"--approve-for-me",
			"-",
		}
		expect(Codex.arguments(req(), nil, P)):toEqual(expected)
	end)

	it("passes the MCP servers of the arm as configuration overrides", function()
		local mcp =
			'{"mcpServers":{"docs":{"command":"docs-server","args":["--root","a b"],"env":{"TOKEN":"x"}},"remote":{"url":"http://127.0.0.1:9/mcp"}}}'
		local given = req()
		given.instructions, given.options =
			nil, { sandbox = "workspace-write", persistSession = true, config = { "a.b=1" } }
		local expected = command {
			"--sandbox",
			"workspace-write",
			"-c",
			'mcp_servers.docs.command="docs-server"',
			"-c",
			'mcp_servers.docs.args=["--root", "a b"]',
			"-c",
			'mcp_servers.docs.env={ "TOKEN" = "x" }',
			"-c",
			'mcp_servers.remote.url="http://127.0.0.1:9/mcp"',
			"-c",
			"a.b=1",
			"-",
		}
		expect(Codex.arguments(given, mcp, P)):toEqual(expected)
	end)

	it("refuses tool lists and unknown options", function()
		local a, b = req(), req()
		a.allowedTools, b.options = { "Read" }, { maxTurns = 3 }
		throws("cannot restrict tools", Codex.arguments, a, nil, P)
		throws('unknown field "maxTurns"', Codex.arguments, b, nil, P)
	end)

	it("reads one end-to-end CLI turn while counting its tools separately", function()
		local t = parse(stream(), P)
		has(t, { status = "success", session = "thread-1", startupSeconds = 0.4, toolCalls = 3, toolErrors = 1 })
		has(t, { messages = 2, turns = 1, usageSource = "result", result = "Done.", turnIntervals = {} })
		expect(t.reportedTurns):toBe(nil)
		expect(#t.turnLatencies):toBe(1)
		expect(t.toolNames):toEqual { command = 1, file_change = 1, mcp__docs__search = 1 }
		expect(t.usage):toEqual { input = 300, cacheCreation = 100, cacheRead = 600, output = 50 }
		expect(t.toolSeconds):toBeCloseTo(1.5)
		expect(t.turnLatencies[1]):toBeCloseTo(7.7)
	end)

	it("measures completed CLI turns and their start intervals", function()
		local lines = stream()
		lines[#lines + 1], lines[#lines + 2] = ln(10, '{"type":"turn.started"}'), ln(15, '{"type":"turn.completed"}')
		local t = parse(lines, P)
		has(t, { turns = 2, turnIntervals = { 9.5 }, toolCalls = 3 })
		expect({ #t.turnLatencies, t.turnLatencies[2] }):toEqual { 2, 5 }
		expect(t.turnLatencies[1]):toBeCloseTo(7.7)
		expect(t.toolSeconds):toBeCloseTo(1.5)
	end)

	it("does not invent a duration for an interrupted CLI turn", function()
		local lines, later = stream(), stream()
		table.remove(lines)
		later[#later + 1] = ln(10, '{"type":"turn.started"}')
		local a, b = parse(lines, P), parse(later, P)
		has(a, { status = "incomplete", turns = 0, turnLatencies = {} })
		has(b, { status = "incomplete", turns = 1 })
		expect(#b.turnLatencies):toBe(1)
		expect(b.turnLatencies[1]):toBeCloseTo(7.7)
	end)

	it("leaves CLI turn durations unavailable without matched timed boundaries", function()
		local lines, untimedLines = stream(), stream()
		table.remove(lines, 2)
		for _, item in untimedLines do
			item.at = nil
		end
		local u, n = parse(lines, P), parse(untimedLines, P)
		expect({ u.turns, u.turnLatencies, u.turnIntervals }):toEqual { 1, {}, {} }
		expect({ n.turnLatencies, n.turnIntervals, n.toolSeconds == nil }):toEqual { {}, {}, true }
	end)

	it("reports a failed turn, a stream error and a stream with no turn", function()
		local lines = stream()
		lines[#lines] = ln(9, '{"type":"turn.failed","error":{"message":"usage limit"}}')
		local f = parse(lines, P)
		has(f, { status = "error", subtype = "turn.failed", result = "usage limit", usageSource = "none" })
		expect(f.turnLatencies):toEqual {}
		local b = parse({ ln(0.1, '{"type":"error","message":"stream disconnected"}'), ln(0.2, "not json") }, P)
		local e = parse({ ln(nil, "{}") }, P)
		has(b, { status = "error", result = "stream disconnected", malformed = 1 })
		has(e, { status = "incomplete", turnLatencies = {} })
	end)

	it("accepts completion after transport recovery but rejects later failures", function()
		local closed = "stream disconnected before completion: websocket closed by server before response.completed"
		local fallback = "Falling back from WebSockets to HTTPS transport. " .. closed
		local lines: { E.Line } = {
			ln(0, '{"type":"turn.started"}'),
			ln(3, ('{"type":"error","message":"Reconnecting... 2/5 (%s)"}'):format(closed)),
			item(14, "completed", ('"id":"item_0","type":"error","message":"%s"'):format(fallback)),
			item(20, "completed", '"id":"item_1","type":"agent_message","text":"answer"'),
			ln(21, '{"type":"turn.completed"}'),
		}
		local ok = parse(lines, P)
		expect({ ok.status, ok.result, ok.turnLatencies, ok.toolCalls }):toEqual { "success", "answer", { 21 }, 0 }
		lines[#lines + 1] = ln(22, '{"type":"error","message":"terminal failure"}')
		local term = parse(lines, P)
		expect({ term.status, term.result }):toEqual { "error", "terminal failure" }
		lines[#lines] = ln(22, '{"type":"turn.started"}')
		lines[#lines + 1] = ln(23, '{"type":"turn.failed","error":{"message":"failed final turn"}}')
		expect(parse(lines, P).status):toBe "error"
	end)
end)

return nil
