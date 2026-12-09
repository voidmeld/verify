--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local AgentEval = require "../src/agent-eval"
local Agy = require "../src/agent-eval/agy"
local Fakes = require "./agent-eval-fakes"
local Lute = require "../src/lute"
local Wire = require "../src/lute/wire"

local function stream(): { AgentEval.Line }
	local events: { { at: number, event: { [string]: unknown } } } = {
		{
			at = 0.5,
			event = {
				event = "init",
				conversation_id = "conv-1",
				init = { model = "gemini-4-neon-medium", tools = { "call_mcp_tool", "read_file" } },
			},
		},
		{
			at = 0.6,
			event = {
				event = "step_update",
				step_update = { conversation_id = "conv-1", step_index = 0, state = "DONE", step_type = "user_input" },
			},
		},
		{
			at = 2.0,
			event = {
				event = "step_update",
				step_update = {
					conversation_id = "conv-1",
					step_index = 1,
					state = "DONE",
					step_type = "agent_response",
					text_delta = "Checking Studio.",
					duration_seconds = 1.4,
					usage = {
						input_tokens = 2000,
						output_tokens = 120,
						thinking_tokens = 80,
						cache_read_tokens = 0,
						total_tokens = 2120,
					},
				},
			},
		},
		{
			at = 2.1,
			event = {
				event = "step_update",
				step_update = {
					conversation_id = "conv-1",
					step_index = 2,
					state = "ACTIVE",
					step_type = "tool",
					tool_name = "call_mcp_tool",
					tool_info = {
						name = "call_mcp_tool",
						parameters = { ServerName = "studio", ToolName = "execute_luau" },
					},
				},
			},
		},
		{
			at = 3.1,
			event = {
				event = "step_update",
				step_update = {
					conversation_id = "conv-1",
					step_index = 2,
					state = "DONE",
					step_type = "tool",
					tool_name = "call_mcp_tool",
					duration_seconds = 1.0,
					tool_info = {
						name = "call_mcp_tool",
						parameters = { ServerName = "studio", ToolName = "execute_luau" },
						error = { type = "runtime", message = "script error" },
					},
				},
			},
		},
		{
			at = 4.0,
			event = {
				event = "step_update",
				step_update = {
					conversation_id = "conv-1",
					step_index = 3,
					state = "DONE",
					step_type = "tool",
					tool_name = "call_mcp_tool",
					duration_seconds = 0.5,
					tool_info = {
						name = "call_mcp_tool",
						parameters = { ServerName = "studio", ToolName = "screen_capture" },
						output = "ok",
					},
				},
			},
		},
		{
			at = 6.0,
			event = {
				event = "step_update",
				step_update = {
					conversation_id = "conv-1",
					step_index = 4,
					state = "ACTIVE",
					step_type = "agent_response",
					text_delta = "All ",
				},
			},
		},
		{
			at = 6.5,
			event = {
				event = "step_update",
				step_update = {
					conversation_id = "conv-1",
					step_index = 4,
					state = "DONE",
					step_type = "agent_response",
					text_delta = "done.",
					duration_seconds = 2.0,
					usage = {
						input_tokens = 500,
						output_tokens = 80,
						thinking_tokens = 30,
						cache_read_tokens = 2100,
						total_tokens = 580,
					},
				},
			},
		},
		{
			at = 6.6,
			event = {
				event = "result",
				result = {
					conversation_id = "conv-1",
					status = "SUCCESS",
					response = "Checking Studio.\nAll done.",
					duration_seconds = 6.6,
					num_turns = 1,
					denied_actions = { { action = "command" } },
					usage = {
						input_tokens = 2500,
						output_tokens = 200,
						thinking_tokens = 110,
						cache_read_tokens = 2100,
						total_tokens = 2700,
					},
				},
			},
		},
	}
	local lines: { AgentEval.Line } = {}
	for _, entry in events do
		table.insert(lines, { at = entry.at, text = Fakes.json(entry.event) })
	end
	return lines
end

describe("agent evaluation Agy adapter", function()
	it("prepares an isolated workspace agent, MCP config, settings and CLI argv", function()
		local memory = Fakes.memory()
		memory.files.makeDirectory "/w"
		local mcp = Fakes.json {
			mcpServers = {
				studio = { command = "studio-mcp", args = { "--scope", "a" }, env = { STUDIO = "1" } },
			},
		}
		local argv = AgentEval.adapters.agyPrepare({
			workspace = "/w",
			instructions = "Build in Studio only.",
			model = "gemini-4-neon-medium",
			options = {
				effort = "medium",
				agent = "studio-author",
				tools = {},
				printTimeout = "30m",
				arguments = { "--sandbox" },
			},
		}, mcp, memory.files, Fakes.json, Lute.parse)
		expect(argv):toEqual {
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
		local agentMd = memory.files.read "/w/.agents/agents/studio-author/agent.md"
		expect(agentMd):toContain "name: studio-author"
		expect(agentMd):toContain "tools: []"
		expect(agentMd):toContain "commandExecutionPolicy: off"
		expect(agentMd):toContain "Build in Studio only."
		local mcpConfig = Wire.record(Lute.parse(memory.files.read "/w/.agents/mcp_config.json"))
		expect(Wire.record(Wire.record(mcpConfig.mcpServers).studio).command):toBe "studio-mcp"
		local settings = Wire.record(Lute.parse(memory.files.read "/w/.agy-eval-settings.json"))
		expect(settings.toolPermission):toBe "always-proceed"
		expect(settings.allowNonWorkspaceAccess):toBe(false)
		local perms = Wire.record(settings.permissions)
		expect(perms.allow):toEqual { "mcp(studio/*)" }
		expect(perms.deny):toEqual { "command(*)", "write_file(*)", "read_file(*)", "read_url(*)", "execute_url(*)" }
	end)

	it("encodes a single-line stream-json user message", function()
		local line = AgentEval.adapters.agyUserMessage 'Line 1\n"Line 2"\t\\end'
		expect(string.sub(line, -1)):toBe "\n"
		local body = string.sub(line, 1, -2)
		expect((string.find(body, "\n", 1, true))):toBe(nil)
		local decoded = Wire.record(Lute.parse(body))
		expect(decoded.event):toBe "user"
		expect(Wire.record(decoded.message).content):toBe 'Line 1\n"Line 2"\t\\end'
	end)

	it("rejects disallowedTools and unknown options", function()
		local memory = Fakes.memory()
		expect(function()
			Agy.prepare(
				{ workspace = "/w", disallowedTools = { "run_command" }, options = {} },
				nil,
				memory.files,
				Fakes.json,
				Lute.parse
			)
		end):toThrow "remove disallowedTools"
		expect(function()
			Agy.prepare(
				{ workspace = "/w", options = { sandbox = "read-only" } },
				nil,
				memory.files,
				Fakes.json,
				Lute.parse
			)
		end):toThrow 'unknown field "sandbox"'
	end)

	it("parses agy stream-json events, canonical MCP tool names, timings and usage", function()
		local transcript = AgentEval.transcript.parseAgyStream(stream(), Lute.parse)
		expect(transcript.status):toBe "success"
		expect(transcript.session):toBe "conv-1"
		expect(transcript.model):toBe "gemini-4-neon-medium"
		expect(transcript.startupSeconds):toBe(0.5)
		expect(transcript.durationSeconds):toBe(6.6)
		expect(transcript.toolCalls):toBe(2)
		expect(transcript.toolErrors):toBe(1)
		expect(transcript.toolNames):toEqual {
			mcp__studio__execute_luau = 1,
			mcp__studio__screen_capture = 1,
		}
		expect(transcript.permissionDenials):toBe(1)
		expect(transcript.messages):toBe(2)
		expect(transcript.turns):toBe(2)
		expect(transcript.reportedTurns):toBe(1)
		expect(transcript.usageSource):toBe "result"
		expect(transcript.usage):toEqual { input = 2500, cacheCreation = 0, cacheRead = 2100, output = 200 }
		expect(AgentEval.transcript.total(transcript.usage)):toBe(4800)
		expect(transcript.result):toBe "All done."
		expect(transcript.toolSeconds):toBeCloseTo(1.5)
		expect(#transcript.turnLatencies):toBe(2)
		expect(transcript.turnLatencies[1]):toBeCloseTo(1.4)
		expect(transcript.turnLatencies[2]):toBeCloseTo(2.0)
		expect(#transcript.turnIntervals):toBe(2)
		expect(transcript.turnIntervals[1]):toBeCloseTo(1.5)
		expect(transcript.turnIntervals[2]):toBeCloseTo(4.5)
	end)

	it("recovers cumulative step usage when interrupted before a result event", function()
		local lines = stream()
		table.remove(lines)
		local interrupted = AgentEval.transcript.parseAgyStream(lines, Lute.parse)
		expect(interrupted.status):toBe "incomplete"
		expect(interrupted.usageSource):toBe "messages"
		expect(interrupted.usage):toEqual { input = 2500, cacheCreation = 0, cacheRead = 2100, output = 200 }
		expect(interrupted.turns):toBe(2)
	end)

	it("reports terminal error status and leaves untimed metrics unavailable", function()
		local failed = AgentEval.transcript.parseAgyStream({
			{
				at = nil,
				text = Fakes.json {
					event = "result",
					result = { status = "ERROR", error = "quota exceeded" },
				},
			},
			{ at = nil, text = "not json" },
		}, Lute.parse)
		expect(failed.status):toBe "error"
		expect(failed.subtype):toBe "error"
		expect(failed.result):toBe "quota exceeded"
		expect(failed.malformed):toBe(1)
		expect(failed.toolSeconds):toBe(nil)
		expect(failed.turnLatencies):toEqual {}
	end)
end)

return nil
