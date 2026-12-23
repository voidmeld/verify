--!strict

local Adapters = require "./adapters"
local Paths = require "../core/path"
local Schema = require "./schema"
local Services = require "./services"
local Transcript = require "./transcript"

export type Request = Adapters.Request

local DEFAULT_AGENT = "verify-eval"
local field, textOf, nonneg, finiteOf, items = Schema.field, Schema.textOf, Schema.nonneg, Schema.finiteOf, Schema.items
local TOOL_RULES: { { rule: string, allow: boolean, names: { string } } } = {
	{ rule = "command(*)", allow = true, names = { "run_command" } },
	{
		rule = "write_file(*)",
		allow = true,
		names = { "write_file", "write_to_file", "edit_file", "replace_file_content", "multi_replace_file_content" },
	},
	{
		rule = "read_file(*)",
		allow = true,
		names = { "read_file", "view_file", "list_dir", "grep_search", "find_by_name" },
	},
	{ rule = "read_url(*)", allow = false, names = { "read_url_content", "search_web" } },
	{ rule = "execute_url(*)", allow = false, names = { "open_browser_url", "browser_subagent" } },
}
local function userMessage(prompt: string): string
	return ('{"event":"user","message":{"content":%s}}\n'):format(Adapters.quote(prompt))
end
local function hasTool(tools: { string }, names: { string }): boolean
	for _, name in names do
		if table.find(tools, name) ~= nil then
			return true
		end
	end
	return false
end
local function prepare(
	request: Request,
	mcp: string?,
	files: Services.Files,
	encode: (value: unknown) -> string,
	decode: (text: string) -> unknown
): { string }
	local label, opts = "agent options", request.options
	Schema.only(opts, label, {
		"command",
		"effort",
		"agent",
		"tools",
		"disableSlashCommands",
		"persistSession",
		"printTimeout",
		"settings",
		"arguments",
	})
	Schema.expect(
		request.disallowedTools == nil or #request.disallowedTools == 0,
		label,
		"the agy adapter restricts tools via allowedTools or options.tools; remove disallowedTools"
	)
	local agentName = Schema.optionalText(opts.agent, label .. ".agent") or DEFAULT_AGENT
	Schema.expect(
		string.match(agentName, "^[%w_%-]+$") ~= nil,
		label .. ".agent",
		("the agent name %q must contain only letters, digits, - or _"):format(agentName)
	)
	local tools: { string } = Schema.optionalTexts(opts.tools, label .. ".tools") or request.allowedTools or {}
	local md: { string } =
		{ "---", "name: " .. agentName, "description: Evaluation agent", if #tools == 0 then "tools: []" else "tools:" }
	for _, tool in tools do
		table.insert(md, "  - " .. tool)
	end
	Adapters.pushAll(md, { "mainAgent: true", "subagent: false" })
	if not hasTool(tools, { "run_command" }) then
		table.insert(md, "commandExecutionPolicy: off")
	end
	table.insert(md, "---")
	if request.instructions ~= nil and request.instructions ~= "" then
		table.insert(md, request.instructions)
	end
	local agentsDir = Paths.join(request.workspace, ".agents/agents/" .. agentName)
	files.makeDirectory(agentsDir)
	files.write(Paths.join(agentsDir, "agent.md"), table.concat(md, "\n") .. "\n")
	local allow: { string }, deny: { string } = {}, {}
	if mcp ~= nil then
		local normalized: { [string]: unknown } = {}
		for _, s in Adapters.parseMcp(mcp, decode, "") do
			table.insert(allow, ("mcp(%s/*)"):format(s.name))
			normalized[s.name] = if s.command ~= nil
				then { command = s.command, args = s.args, env = s.env }
				else { url = s.url }
		end
		files.makeDirectory(Paths.join(request.workspace, ".agents"))
		files.write(Paths.join(request.workspace, ".agents/mcp_config.json"), encode { mcpServers = normalized })
	end
	if #allow == 0 then
		table.insert(deny, "mcp(*)")
	end
	for _, e in TOOL_RULES do
		local present = hasTool(tools, e.names)
		if present and e.allow then
			table.insert(allow, e.rule)
		elseif not present then
			table.insert(deny, e.rule)
		end
	end
	local settings: { [string]: unknown } = {
		toolPermission = "always-proceed",
		allowNonWorkspaceAccess = false,
		permissions = { allow = allow, deny = deny },
	}
	if opts.settings ~= nil then
		for k, v in Schema.record(opts.settings, label .. ".settings") do
			settings[k] = v
		end
	end
	local settingsPath = Paths.join(request.workspace, ".agy-eval-settings.json")
	files.write(settingsPath, encode(settings))
	local argv: { string } = table.clone(Schema.optionalTexts(opts.command, label .. ".command") or { "agy" })
	Adapters.pushAll(argv, { "--input-format", "stream-json", "--output-format", "stream-json" })
	Adapters.pushFlag(argv, "--model", request.model)
	Adapters.pushFlag(argv, "--effort", Schema.optionalText(opts.effort, label .. ".effort"))
	Adapters.pushFlag(argv, "--agent", agentName)
	Adapters.pushFlag(argv, "--settings", settingsPath)
	if Schema.flag(opts.disableSlashCommands, label .. ".disableSlashCommands", true) then
		table.insert(argv, "--disable-slash-commands")
	end
	Adapters.pushFlag(argv, "--print-timeout", Schema.optionalText(opts.printTimeout, label .. ".printTimeout"))
	Adapters.pushAll(argv, Schema.optionalTexts(opts.arguments, label .. ".arguments"))
	return argv
end
local function agyUsage(v: unknown): Transcript.Usage?
	return if type(v) == "table"
		then {
			input = nonneg(field(v, "input_tokens")),
			cacheCreation = 0,
			cacheRead = nonneg(field(v, "cache_read_tokens")),
			output = nonneg(field(v, "output_tokens")),
		}
		else nil
end
local function parse(
	lines: { Services.Line },
	decode: (text: string) -> unknown,
	onEvent: ((event: unknown) -> ())?
): Transcript.Transcript
	local stepUsage: { [number]: Transcript.Usage }, stepOrder: { number } = {}, {}
	local toolCounted: { [number]: boolean }, toolErrored: { [number]: boolean }, responseDone: { [number]: boolean } =
		{}, {}, {}
	local toolStarted: { [number]: number? }, responseStarted: { [number]: number? } = {}, {}
	local responseChunks: { [number]: { string } }, intervals: { { number } } = {}, {}
	local lastResponseAt: number?, initAt: number?, resultUsage: Transcript.Usage?, lastStepText: string? =
		nil, nil, nil, nil
	local transcript, timed = Transcript.stream(
		lines,
		decode,
		function(t: Transcript.Transcript, event: unknown, at: number?)
			if onEvent ~= nil then
				onEvent(event)
			end
			local kind = textOf(field(event, "event"))
			if kind == "init" then
				local init = field(event, "init")
				t.session, t.model =
					textOf(field(event, "conversation_id")) or t.session, textOf(field(init, "model")) or t.model
				Transcript.addStrings(t.tools, field(init, "tools"))
				if at ~= nil and initAt == nil then
					initAt, t.startupSeconds = at, at
				end
			elseif kind == "step_update" then
				local u = field(event, "step_update")
				t.session = textOf(field(u, "conversation_id")) or t.session
				local idx, state, stepType =
					finiteOf(field(u, "step_index")) or t.events,
					textOf(field(u, "state")),
					textOf(field(u, "step_type"))
				Transcript.mergeMaxUsage(stepUsage, stepOrder, idx, agyUsage(field(u, "usage")))
				if stepType == "tool" then
					local info = field(u, "tool_info")
					if not toolCounted[idx] then
						toolCounted[idx], toolStarted[idx] = true, at
						local name = textOf(field(u, "tool_name")) or textOf(field(info, "name")) or "unknown"
						if name == "call_mcp_tool" then
							local p = field(info, "parameters")
							name = ("mcp__%s__%s"):format(
								textOf(field(p, "ServerName")) or textOf(field(p, "server_name")) or "?",
								textOf(field(p, "ToolName")) or textOf(field(p, "tool_name")) or "?"
							)
						end
						Transcript.recordTool(t, name)
					end
					if state == "DONE" or state == "ERROR" then
						if (state == "ERROR" or field(info, "error") ~= nil) and not toolErrored[idx] then
							toolErrored[idx], t.toolErrors = true, t.toolErrors + 1
						end
						if at ~= nil then
							local from, dur = toolStarted[idx], finiteOf(field(u, "duration_seconds"))
							if from ~= nil and from < at then
								table.insert(intervals, { from, at })
							elseif dur ~= nil and dur >= 0 then
								table.insert(intervals, { math.max(0, at - dur), at })
							elseif from ~= nil then
								table.insert(intervals, { from, at })
							end
						end
					end
				elseif stepType == "agent_response" then
					responseStarted[idx] = responseStarted[idx] or at
					local delta = textOf(field(u, "text_delta"))
					if delta ~= nil and delta ~= "" then
						local chunks = responseChunks[idx] or {}
						responseChunks[idx] = chunks
						table.insert(chunks, delta)
					end
					if state == "DONE" and not responseDone[idx] then
						responseDone[idx], t.messages = true, t.messages + 1
						local chunks = responseChunks[idx]
						if chunks ~= nil then
							local combined = table.concat(chunks)
							if string.find(combined, "%S") ~= nil then
								lastStepText = combined
								Transcript.setResult(t, combined)
							end
						end
						if at ~= nil then
							local dur, started, base =
								finiteOf(field(u, "duration_seconds")), responseStarted[idx], lastResponseAt or initAt
							if dur ~= nil and dur >= 0 then
								table.insert(t.turnLatencies, dur)
							elseif started ~= nil and at >= started then
								table.insert(t.turnLatencies, at - started)
							end
							if base ~= nil and at >= base then
								table.insert(t.turnIntervals, at - base)
							end
							lastResponseAt = at
						end
					end
				end
			elseif kind == "result" then
				local res = field(event, "result")
				t.session = textOf(field(res, "conversation_id")) or t.session
				local rawStatus = textOf(field(res, "status"))
				if rawStatus ~= nil then
					t.subtype = string.lower(rawStatus)
					t.status = if rawStatus == "SUCCESS"
						then "success"
						elseif rawStatus == "WAITING" or rawStatus == "RUNNING" then "incomplete"
						else "error"
				end
				t.durationSeconds, t.reportedTurns =
					finiteOf(field(res, "duration_seconds")) or t.durationSeconds,
					finiteOf(field(res, "num_turns")) or t.reportedTurns
				t.permissionDenials = #items(field(res, "denied_actions"))
				local msg, resp = textOf(field(res, "error")), textOf(field(res, "response"))
				Transcript.setResult(
					t,
					if msg ~= nil and msg ~= ""
						then msg
						elseif lastStepText ~= nil then lastStepText
						elseif resp ~= nil and resp ~= "" then resp
						else nil
				)
				resultUsage = agyUsage(field(res, "usage"))
			end
		end
	)
	Transcript.applyUsage(transcript, nil, resultUsage, stepOrder, stepUsage)
	transcript.turns = if transcript.messages > 0 then transcript.messages else (transcript.reportedTurns or 0)
	Transcript.finalize(transcript, timed, intervals)
	return transcript
end

return { DEFAULT_AGENT = DEFAULT_AGENT, prepare = prepare, userMessage = userMessage, parse = parse }
