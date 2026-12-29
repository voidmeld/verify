--!strict

local Schema = require "./schema"
local Services = require "./services"

export type Usage = { input: number, cacheCreation: number, cacheRead: number, output: number }
export type Status = "success" | "error" | "incomplete"
export type Transcript = {
	status: Status,
	subtype: string?,
	model: string?,
	session: string?,
	version: string?,
	tools: { string },
	mcpServers: { { name: string, status: string } },
	turns: number,
	reportedTurns: number?,
	messages: number,
	subagentMessages: number,
	usage: Usage,
	usageSource: "models" | "result" | "messages" | "none",
	modelUsage: { [string]: Usage },
	costUsd: number?,
	durationSeconds: number?,
	apiSeconds: number?,
	startupSeconds: number?,
	toolSeconds: number?,
	turnLatencies: { number },
	turnIntervals: { number },
	toolCalls: number,
	toolErrors: number,
	toolNames: { [string]: number },
	permissionDenials: number,
	result: string?,
	malformed: number,
	events: number,
	lastAt: number?,
}

local RESULT_LIMIT = 4000
local field, textOf, nonneg, finiteOf, items = Schema.field, Schema.textOf, Schema.nonneg, Schema.finiteOf, Schema.items

local function total(u: Usage): number
	return u.input + u.cacheCreation + u.cacheRead + u.output
end
local function addUsage(into: Usage, v: Usage)
	into.input, into.cacheCreation, into.cacheRead, into.output =
		into.input + v.input, into.cacheCreation + v.cacheCreation, into.cacheRead + v.cacheRead, into.output + v.output
end
local function mergeMaxUsage<K>(map: { [K]: Usage }, order: { K }?, key: K, u: Usage?)
	if u == nil then
		return
	end
	local k = map[key]
	if k == nil then
		map[key] = u
		if order ~= nil then
			table.insert(order, key)
		end
	else
		k.input, k.cacheCreation, k.cacheRead, k.output =
			math.max(k.input, u.input),
			math.max(k.cacheCreation, u.cacheCreation),
			math.max(k.cacheRead, u.cacheRead),
			math.max(k.output, u.output)
	end
end
local function applyUsage<K>(
	t: Transcript,
	models: { [string]: Usage }?,
	resultUsage: Usage?,
	order: { K },
	map: { [K]: Usage }
)
	if models ~= nil then
		t.usageSource, t.modelUsage = "models", models
		for _, name in Schema.sortedKeys(models) do
			addUsage(t.usage, models[name])
		end
	elseif resultUsage ~= nil then
		t.usageSource = "result"
		addUsage(t.usage, resultUsage)
	elseif #order > 0 then
		t.usageSource = "messages"
		for _, key in order do
			if map[key] ~= nil then
				addUsage(t.usage, map[key])
			end
		end
	end
end
local function addStrings(target: { string }, raw: unknown)
	for _, item in items(raw) do
		if type(item) == "string" then
			table.insert(target, item)
		end
	end
end
local function recordTool(t: Transcript, name: string)
	t.toolCalls, t.toolNames[name] = t.toolCalls + 1, (t.toolNames[name] or 0) + 1
end
local function setResult(t: Transcript, text: string?)
	if text ~= nil then
		t.result = string.sub(text, 1, RESULT_LIMIT)
	end
end
local function union(intervals: { { number } }): number
	table.sort(intervals, function(l: { number }, r: { number })
		return l[1] < r[1]
	end)
	local sum, endAt, startAt: number? = 0, 0, nil
	for _, iv in intervals do
		if startAt == nil then
			startAt, endAt = iv[1], iv[2]
		elseif iv[1] <= endAt then
			endAt = math.max(endAt, iv[2])
		else
			sum, startAt, endAt = sum + (endAt - startAt), iv[1], iv[2]
		end
	end
	return if startAt ~= nil then sum + (endAt - startAt) else sum
end
local function stream(
	lines: { Services.Line },
	decode: (text: string) -> unknown,
	onEvent: (t: Transcript, event: unknown, at: number?) -> (),
	observe: ((event: unknown) -> ())?
): (Transcript, boolean)
	local t: Transcript = {
		status = "incomplete",
		tools = {},
		mcpServers = {},
		turns = 0,
		messages = 0,
		subagentMessages = 0,
		usage = { input = 0, cacheCreation = 0, cacheRead = 0, output = 0 },
		usageSource = "none",
		modelUsage = {},
		turnLatencies = {},
		turnIntervals = {},
		toolCalls = 0,
		toolErrors = 0,
		toolNames = {},
		permissionDenials = 0,
		malformed = 0,
		events = 0,
	}
	local timed = true
	for _, line in lines do
		if string.find(line.text, "%S") == nil then
			continue
		end
		local parsed, event = pcall(decode, line.text)
		if not parsed or type(event) ~= "table" then
			t.malformed += 1
			continue
		end
		t.events += 1
		local at = line.at
		timed = timed and at ~= nil
		if observe ~= nil then
			observe(event)
		end
		onEvent(t, event, at)
		t.lastAt = at or t.lastAt
	end
	return t, timed
end
local function finalize(t: Transcript, timed: boolean, intervals: { { number } }, clearTurns: boolean?)
	if timed and t.events > 0 then
		t.toolSeconds = union(intervals)
	else
		clearTurns = true
	end
	if clearTurns then
		t.turnLatencies, t.turnIntervals = {}, {}
	end
end
local function apiUsage(v: unknown, camel: boolean?): Usage?
	if type(v) ~= "table" then
		return nil
	end
	return {
		input = nonneg(field(v, if camel then "inputTokens" else "input_tokens")),
		cacheCreation = nonneg(field(v, if camel then "cacheCreationInputTokens" else "cache_creation_input_tokens")),
		cacheRead = nonneg(field(v, if camel then "cacheReadInputTokens" else "cache_read_input_tokens")),
		output = nonneg(field(v, if camel then "outputTokens" else "output_tokens")),
	}
end
local function parseClaudeStream(lines: { Services.Line }, decode: (text: string) -> unknown): Transcript
	local msgUsage: { [string]: Usage }, msgOrder: { string }, seenMsg: { [string]: boolean } = {}, {}, {}
	local toolStarted: { [string]: number? }, toolSubagent: { [string]: boolean }, intervals: { { number } } =
		{}, {}, {}
	local prevAt: number?, lastTurnAt: number?, initAt: number?, resultUsage: Usage?, resultModels: { [string]: Usage }? =
		nil, nil, nil, nil, nil
	local transcript, timed = stream(lines, decode, function(t: Transcript, event: unknown, at: number?)
		local kind, subagent = textOf(field(event, "type")), textOf(field(event, "parent_tool_use_id")) ~= nil
		if kind == "system" and field(event, "subtype") == "init" then
			t.model, t.session, t.version =
				textOf(field(event, "model")) or t.model,
				textOf(field(event, "session_id")) or t.session,
				textOf(field(event, "claude_code_version")) or t.version
			addStrings(t.tools, field(event, "tools"))
			for _, s in items(field(event, "mcp_servers")) do
				local name = textOf(field(s, "name"))
				if name ~= nil then
					table.insert(t.mcpServers, { name = name, status = textOf(field(s, "status")) or "" })
				end
			end
			if at ~= nil and initAt == nil then
				initAt, t.startupSeconds = at, at
			end
		elseif kind == "assistant" then
			local msg = field(event, "message")
			local id = textOf(field(msg, "id")) or ("line-" .. tostring(t.events))
			if not seenMsg[id] then
				seenMsg[id] = true
				table.insert(msgOrder, id)
				if subagent then
					t.subagentMessages += 1
				else
					t.messages += 1
					if at ~= nil then
						table.insert(t.turnLatencies, math.max(0, at - (prevAt or initAt or 0)))
						table.insert(t.turnIntervals, math.max(0, at - (lastTurnAt or initAt or 0)))
						lastTurnAt = at
					end
				end
			end
			mergeMaxUsage(msgUsage, nil, id, apiUsage(field(msg, "usage")))
			for _, b in items(field(msg, "content")) do
				if field(b, "type") == "tool_use" then
					local tid = textOf(field(b, "id"))
					if tid ~= nil and toolStarted[tid] == nil and toolSubagent[tid] == nil then
						recordTool(t, textOf(field(b, "name")) or "unknown")
						toolStarted[tid], toolSubagent[tid] = at, subagent
					end
				end
			end
		elseif kind == "user" then
			for _, b in items(field(field(event, "message"), "content")) do
				if field(b, "type") == "tool_result" then
					t.toolErrors += if field(b, "is_error") == true then 1 else 0
					local tid = textOf(field(b, "tool_use_id"))
					local started = if tid ~= nil then toolStarted[tid] else nil
					if started ~= nil and at ~= nil and tid ~= nil and not toolSubagent[tid] then
						table.insert(intervals, { started, math.max(started, at) })
					end
				end
			end
		elseif kind == "result" then
			t.subtype = textOf(field(event, "subtype"))
			t.status = if t.subtype == "success" and field(event, "is_error") ~= true then "success" else "error"
			t.reportedTurns, t.costUsd =
				finiteOf(field(event, "num_turns")) or t.reportedTurns,
				finiteOf(field(event, "total_cost_usd")) or t.costUsd
			t.durationSeconds, t.apiSeconds =
				finiteOf(field(event, "duration_ms"), 1000) or t.durationSeconds,
				finiteOf(field(event, "duration_api_ms"), 1000) or t.apiSeconds
			t.session, t.permissionDenials =
				textOf(field(event, "session_id")) or t.session, #items(field(event, "permission_denials"))
			setResult(t, textOf(field(event, "result")))
			resultUsage = apiUsage(field(event, "usage"))
			local models = field(event, "modelUsage")
			if type(models) == "table" then
				local collected: { [string]: Usage }, found = {}, false
				for name, entry in models do
					local parsed = if type(name) == "string" then apiUsage(entry, true) else nil
					if type(name) == "string" and parsed ~= nil then
						collected[name], found = parsed, true
					end
				end
				resultModels = if found then collected else resultModels
			end
		end
		prevAt = at or prevAt
	end)
	applyUsage(transcript, resultModels, resultUsage, msgOrder, msgUsage)
	transcript.turns = transcript.reportedTurns or transcript.messages
	finalize(transcript, timed, intervals)
	return transcript
end

return {
	parseClaudeStream = parseClaudeStream,
	total = total,
	union = union,
	addUsage = addUsage,
	mergeMaxUsage = mergeMaxUsage,
	applyUsage = applyUsage,
	addStrings = addStrings,
	recordTool = recordTool,
	setResult = setResult,
	stream = stream,
	finalize = finalize,
}
