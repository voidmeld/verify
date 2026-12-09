--!strict

local Paths = require "../core/path"
local Schema = require "./schema"
local Services = require "./services"
local Transcript = require "./transcript"

export type Request = {
	workspace: string,
	instructions: string?,
	allowedTools: { string }?,
	disallowedTools: { string }?,
	model: string?,
	options: { [string]: unknown },
}

local RESULT_LIMIT = 4000
local DEFAULT_AGENT = "verify-eval"

local ESCAPES: { [string]: string } = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\t"] = "\\t",
	["\n"] = "\\n",
	["\f"] = "\\f",
	["\r"] = "\\r",
}

local function jsonString(text: string): string
	local escaped = string.gsub(text, '[%c"\\]', function(character: string): string
		return ESCAPES[character] or ("\\u%04X"):format(string.byte(character))
	end)
	return '"' .. escaped .. '"'
end

local function userMessage(prompt: string): string
	return ('{"event":"user","message":{"content":%s}}\n'):format(jsonString(prompt))
end

local function checkedString(value: unknown): string
	assert(type(value) == "string")
	return value
end

local function checkedNumber(value: unknown): number
	assert(type(value) == "number")
	return value
end

local function field(value: unknown, key: string): unknown
	if type(value) ~= "table" then
		return nil
	end
	for name, item in value do
		if name == key then
			if type(item) == "userdata" then
				return nil
			end
			return item
		end
	end
	return nil
end

local function textOf(value: unknown): string?
	return if type(value) == "string" then value else nil
end

local function count(value: unknown): number
	if type(value) == "number" and Schema.finite(value) and value >= 0 then
		return value
	end
	return 0
end

local function list(value: unknown): { unknown }
	if type(value) ~= "table" then
		return {}
	end
	local result: { unknown } = {}
	for _, item in value do
		table.insert(result, item)
	end
	return result
end

local function mcpServerNames(text: string, decode: (text: string) -> unknown): ({ string }, { [string]: unknown })
	local label = "MCP configuration"
	local document = Schema.record(decode(text), label)
	local servers = Schema.record(document.mcpServers, label .. ".mcpServers")
	local names: { string } = {}
	local normalized: { [string]: unknown } = {}
	for _, name in Schema.sortedKeys(servers) do
		local server = Schema.record(servers[name], ("%s.mcpServers.%s"):format(label, name))
		if string.match(name, "^[%w_%-]+$") == nil then
			Schema.fail(label, ("the server name %q is not a bare configuration key"):format(name))
		end
		local command = Schema.optionalText(server.command, name .. ".command")
		local url = Schema.optionalText(server.url, name .. ".url")
		if command ~= nil then
			local entry: { [string]: unknown } = { command = command }
			local args = Schema.optionalTexts(server.args, name .. ".args")
			if args ~= nil then
				entry.args = args
			end
			if server.env ~= nil then
				entry.env = Schema.dictionary(server.env, name .. ".env")
			end
			normalized[name] = entry
		elseif url ~= nil then
			normalized[name] = { url = url }
		else
			Schema.fail(label, ("the server %s has neither command nor url"):format(name))
		end
		table.insert(names, name)
	end
	return names, normalized
end

local function hasTool(tools: { string }, names: { string }): boolean
	for _, name in names do
		if table.find(tools, name) ~= nil then
			return true
		end
	end
	return false
end

local function agentMarkdown(agentName: string, tools: { string }, instructions: string?): string
	local lines: { string } = {
		"---",
		"name: " .. agentName,
		"description: Evaluation agent",
	}
	if #tools == 0 then
		table.insert(lines, "tools: []")
	else
		table.insert(lines, "tools:")
		for _, tool in tools do
			table.insert(lines, "  - " .. tool)
		end
	end
	table.insert(lines, "mainAgent: true")
	table.insert(lines, "subagent: false")
	if not hasTool(tools, { "run_command" }) then
		table.insert(lines, "commandExecutionPolicy: off")
	end
	table.insert(lines, "---")
	if instructions ~= nil and instructions ~= "" then
		table.insert(lines, instructions)
	end
	return table.concat(lines, "\n") .. "\n"
end

local function prepare(
	request: Request,
	mcp: string?,
	files: Services.Files,
	encode: (value: unknown) -> string,
	decode: (text: string) -> unknown
): { string }
	local label = "agent options"
	local options = request.options
	Schema.only(options, label, {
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
	if request.disallowedTools ~= nil and #request.disallowedTools > 0 then
		Schema.fail(label, "the agy adapter restricts tools via allowedTools or options.tools; remove disallowedTools")
	end
	local agentName = Schema.optionalText(options.agent, label .. ".agent") or DEFAULT_AGENT
	if string.match(agentName, "^[%w_%-]+$") == nil then
		Schema.fail(
			label .. ".agent",
			("the agent name %q must contain only letters, digits, - or _"):format(agentName)
		)
	end
	local tools: { string } = Schema.optionalTexts(options.tools, label .. ".tools") or request.allowedTools or {}
	local agentsDir = Paths.join(request.workspace, ".agents/agents/" .. agentName)
	files.makeDirectory(agentsDir)
	files.write(Paths.join(agentsDir, "agent.md"), agentMarkdown(agentName, tools, request.instructions))

	local serverNames: { string } = {}
	if mcp ~= nil then
		local normalized: { [string]: unknown }
		serverNames, normalized = mcpServerNames(mcp, decode)
		files.makeDirectory(Paths.join(request.workspace, ".agents"))
		files.write(Paths.join(request.workspace, ".agents/mcp_config.json"), encode { mcpServers = normalized })
	end

	local allow: { string } = {}
	local deny: { string } = {}
	for _, server in serverNames do
		table.insert(allow, ("mcp(%s/*)"):format(server))
	end
	if #serverNames == 0 then
		table.insert(deny, "mcp(*)")
	end
	if hasTool(tools, { "run_command" }) then
		table.insert(allow, "command(*)")
	else
		table.insert(deny, "command(*)")
	end
	if
		hasTool(
			tools,
			{ "write_file", "write_to_file", "edit_file", "replace_file_content", "multi_replace_file_content" }
		)
	then
		table.insert(allow, "write_file(*)")
	else
		table.insert(deny, "write_file(*)")
	end
	if hasTool(tools, { "read_file", "view_file", "list_dir", "grep_search", "find_by_name" }) then
		table.insert(allow, "read_file(*)")
	else
		table.insert(deny, "read_file(*)")
	end
	if not hasTool(tools, { "read_url_content", "search_web" }) then
		table.insert(deny, "read_url(*)")
	end
	if not hasTool(tools, { "open_browser_url", "browser_subagent" }) then
		table.insert(deny, "execute_url(*)")
	end

	local settings: { [string]: unknown } = {
		toolPermission = "always-proceed",
		allowNonWorkspaceAccess = false,
		permissions = {
			allow = allow,
			deny = deny,
		},
	}
	if options.settings ~= nil then
		for key, value in Schema.record(options.settings, label .. ".settings") do
			settings[key] = value
		end
	end
	local settingsPath = Paths.join(request.workspace, ".agy-eval-settings.json")
	files.write(settingsPath, encode(settings))

	local argv: { string } = table.clone(Schema.optionalTexts(options.command, label .. ".command") or { "agy" })
	for _, word in { "--input-format", "stream-json", "--output-format", "stream-json" } do
		table.insert(argv, word)
	end
	if request.model ~= nil then
		table.insert(argv, "--model")
		table.insert(argv, request.model)
	end
	local effort = Schema.optionalText(options.effort, label .. ".effort")
	if effort ~= nil then
		table.insert(argv, "--effort")
		table.insert(argv, effort)
	end
	table.insert(argv, "--agent")
	table.insert(argv, agentName)
	table.insert(argv, "--settings")
	table.insert(argv, settingsPath)
	if Schema.flag(options.disableSlashCommands, label .. ".disableSlashCommands", true) then
		table.insert(argv, "--disable-slash-commands")
	end
	local printTimeout = Schema.optionalText(options.printTimeout, label .. ".printTimeout")
	if printTimeout ~= nil then
		table.insert(argv, "--print-timeout")
		table.insert(argv, printTimeout)
	end
	local extra: { string } = Schema.optionalTexts(options.arguments, label .. ".arguments") or {}
	for _, word in extra do
		table.insert(argv, word)
	end
	return argv
end

local function agyUsage(value: unknown): Transcript.Usage?
	if type(value) ~= "table" then
		return nil
	end
	return {
		input = count(field(value, "input_tokens")),
		cacheCreation = 0,
		cacheRead = count(field(value, "cache_read_tokens")),
		output = count(field(value, "output_tokens")),
	}
end

local function addUsage(into: Transcript.Usage, value: Transcript.Usage)
	into.input += value.input
	into.cacheCreation += value.cacheCreation
	into.cacheRead += value.cacheRead
	into.output += value.output
end

local function canonicalToolName(update: unknown): string
	local info = field(update, "tool_info")
	local name = textOf(field(update, "tool_name")) or textOf(field(info, "name")) or "unknown"
	if name == "call_mcp_tool" then
		local params = field(info, "parameters")
		local server = textOf(field(params, "ServerName")) or textOf(field(params, "server_name")) or "?"
		local tool = textOf(field(params, "ToolName")) or textOf(field(params, "tool_name")) or "?"
		return ("mcp__%s__%s"):format(server, tool)
	end
	return name
end

local function parse(lines: { Services.Line }, decode: (text: string) -> unknown): Transcript.Transcript
	local transcript = Transcript.parseClaudeStream({}, function(): unknown
		return nil
	end)
	local stepUsage: { [number]: Transcript.Usage } = {}
	local stepOrder: { number } = {}
	local toolCounted: { [number]: boolean } = {}
	local toolErrored: { [number]: boolean } = {}
	local toolStarted: { [number]: number? } = {}
	local intervals: { { number } } = {}
	local responseChunks: { [number]: { string } } = {}
	local responseDone: { [number]: boolean } = {}
	local responseStarted: { [number]: number? } = {}
	local lastResponseAt: number? = nil
	local initAt: number? = nil
	local timed = true
	local resultUsage: Transcript.Usage? = nil
	local lastStepText: string? = nil

	for _, line in lines do
		if string.match(line.text, "^%s*$") ~= nil then
			continue
		end
		local parsed, event = pcall(decode, line.text)
		if not parsed or type(event) ~= "table" then
			transcript.malformed += 1
			continue
		end
		transcript.events += 1
		if line.at == nil then
			timed = false
		end
		local at = line.at
		local kind = textOf(field(event, "event"))
		if kind == "init" then
			local init = field(event, "init")
			transcript.session = textOf(field(event, "conversation_id")) or transcript.session
			transcript.model = textOf(field(init, "model")) or transcript.model
			for _, tool in list(field(init, "tools")) do
				if type(tool) == "string" then
					table.insert(transcript.tools, tool)
				end
			end
			if at ~= nil and initAt == nil then
				initAt = at
				transcript.startupSeconds = at
			end
		elseif kind == "step_update" then
			local update = field(event, "step_update")
			transcript.session = textOf(field(update, "conversation_id")) or transcript.session
			local rawIndex = field(update, "step_index")
			local stepIndex = if type(rawIndex) == "number" and Schema.finite(rawIndex)
				then rawIndex
				else transcript.events
			local state = textOf(field(update, "state"))
			local stepType = textOf(field(update, "step_type"))
			local usage = agyUsage(field(update, "usage"))
			if usage ~= nil then
				local known = stepUsage[stepIndex]
				if known == nil then
					stepUsage[stepIndex] = usage
					table.insert(stepOrder, stepIndex)
				else
					known.input = math.max(known.input, usage.input)
					known.cacheRead = math.max(known.cacheRead, usage.cacheRead)
					known.output = math.max(known.output, usage.output)
				end
			end
			if stepType == "tool" then
				if not toolCounted[stepIndex] then
					toolCounted[stepIndex] = true
					local name = canonicalToolName(update)
					transcript.toolCalls += 1
					transcript.toolNames[name] = (transcript.toolNames[name] or 0) + 1
					toolStarted[stepIndex] = at
				end
				if state == "DONE" or state == "ERROR" then
					local info = field(update, "tool_info")
					local hasError = state == "ERROR" or field(info, "error") ~= nil
					if hasError and not toolErrored[stepIndex] then
						toolErrored[stepIndex] = true
						transcript.toolErrors += 1
					end
					if at ~= nil then
						local from = toolStarted[stepIndex]
						local duration = field(update, "duration_seconds")
						if from ~= nil and from < at then
							table.insert(intervals, { from, at })
						elseif type(duration) == "number" and Schema.finite(duration) and duration >= 0 then
							table.insert(intervals, { math.max(0, at - duration), at })
						elseif from ~= nil then
							table.insert(intervals, { from, at })
						end
					end
				end
			elseif stepType == "agent_response" then
				if responseStarted[stepIndex] == nil then
					responseStarted[stepIndex] = at
				end
				local delta = textOf(field(update, "text_delta"))
				if delta ~= nil and delta ~= "" then
					local chunks = responseChunks[stepIndex]
					if chunks == nil then
						chunks = {}
						responseChunks[stepIndex] = chunks
					end
					table.insert(chunks, delta)
				end
				if state == "DONE" and not responseDone[stepIndex] then
					responseDone[stepIndex] = true
					transcript.messages += 1
					local chunks = responseChunks[stepIndex]
					if chunks ~= nil then
						local combined = table.concat(chunks)
						if string.match(combined, "%S") ~= nil then
							lastStepText = combined
							transcript.result = string.sub(combined, 1, RESULT_LIMIT)
						end
					end
					local duration = field(update, "duration_seconds")
					if at ~= nil then
						if type(duration) == "number" and Schema.finite(duration) and duration >= 0 then
							table.insert(transcript.turnLatencies, duration)
						else
							local started = responseStarted[stepIndex]
							if started ~= nil and at >= started then
								table.insert(transcript.turnLatencies, at - started)
							end
						end
						local base = lastResponseAt or initAt
						if base ~= nil and at >= base then
							table.insert(transcript.turnIntervals, at - base)
						end
						lastResponseAt = at
					end
				end
			end
		elseif kind == "result" then
			local result = field(event, "result")
			transcript.session = textOf(field(result, "conversation_id")) or transcript.session
			local rawStatus = textOf(field(result, "status"))
			if rawStatus == "SUCCESS" then
				transcript.status = "success"
				transcript.subtype = "success"
			elseif rawStatus == "WAITING" or rawStatus == "RUNNING" then
				transcript.status = "incomplete"
				transcript.subtype = string.lower(rawStatus)
			elseif rawStatus ~= nil then
				transcript.status = "error"
				transcript.subtype = string.lower(rawStatus)
			end
			local duration = field(result, "duration_seconds")
			if Schema.finite(duration) then
				transcript.durationSeconds = checkedNumber(duration)
			end
			local reported = field(result, "num_turns")
			if Schema.finite(reported) then
				transcript.reportedTurns = checkedNumber(reported)
			end
			transcript.permissionDenials = #list(field(result, "denied_actions"))
			local message = textOf(field(result, "error"))
			local responseText = textOf(field(result, "response"))
			if message ~= nil and message ~= "" then
				transcript.result = string.sub(message, 1, RESULT_LIMIT)
			elseif lastStepText ~= nil then
				transcript.result = string.sub(checkedString(lastStepText), 1, RESULT_LIMIT)
			elseif responseText ~= nil and responseText ~= "" then
				transcript.result = string.sub(responseText, 1, RESULT_LIMIT)
			end
			resultUsage = agyUsage(field(result, "usage"))
		end
		if at ~= nil then
			transcript.lastAt = at
		end
	end

	if resultUsage ~= nil then
		transcript.usageSource = "result"
		addUsage(transcript.usage, resultUsage)
	elseif #stepOrder > 0 then
		transcript.usageSource = "messages"
		for _, index in stepOrder do
			local usage = stepUsage[index]
			if usage ~= nil then
				addUsage(transcript.usage, usage)
			end
		end
	end
	transcript.turns = if transcript.messages > 0 then transcript.messages else (transcript.reportedTurns or 0)
	if timed and transcript.events > 0 then
		transcript.toolSeconds = Transcript.union(intervals)
	else
		transcript.turnLatencies = {}
		transcript.turnIntervals = {}
	end
	return transcript
end

return {
	DEFAULT_AGENT = DEFAULT_AGENT,
	prepare = prepare,
	userMessage = userMessage,
	parse = parse,
}
