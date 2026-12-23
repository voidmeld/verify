--!strict

local Adapters = require "./adapters"
local Schema = require "./schema"
local Services = require "./services"
local Transcript = require "./transcript"

export type Request = Adapters.Request

local TOOL_ITEMS: { [string]: boolean } =
	{ command_execution = true, file_change = true, mcp_tool_call = true, web_search = true, todo_list = true }
local field, textOf, nonneg, quote, pushFlag =
	Schema.field, Schema.textOf, Schema.nonneg, Adapters.quote, Adapters.pushFlag

local function tomlList(values: { string }): string
	local quoted: { string } = {}
	for i, v in values do
		quoted[i] = quote(v)
	end
	return "[" .. table.concat(quoted, ", ") .. "]"
end
local function tomlTable(values: { [string]: string }): string
	local entries: { string } = {}
	for _, k in Schema.sortedKeys(values) do
		table.insert(entries, ("%s = %s"):format(quote(k), quote(values[k])))
	end
	return "{ " .. table.concat(entries, ", ") .. " }"
end
local function arguments(request: Request, mcp: string?, decode: (text: string) -> unknown): { string }
	local label, opts = "agent options", request.options
	Schema.only(opts, label, { "command", "effort", "sandbox", "persistSession", "config", "arguments" })
	Schema.expect(
		(request.allowedTools == nil or #request.allowedTools == 0)
			and (request.disallowedTools == nil or #request.disallowedTools == 0),
		label,
		"the codex adapter cannot restrict tools; remove allowedTools and disallowedTools"
	)
	local argv: { string } = table.clone(Schema.optionalTexts(opts.command, label .. ".command") or { "codex" })
	Adapters.pushAll(argv, { "exec", "--json", "--skip-git-repo-check", "-C", request.workspace })
	pushFlag(argv, "-m", request.model)
	pushFlag(argv, "--sandbox", Schema.optionalText(opts.sandbox, label .. ".sandbox"))
	if not Schema.flag(opts.persistSession, label .. ".persistSession", false) then
		table.insert(argv, "--ephemeral")
	end
	local effort = Schema.optionalText(opts.effort, label .. ".effort")
	pushFlag(argv, "-c", if effort ~= nil then "model_reasoning_effort=" .. quote(effort) else nil)
	pushFlag(
		argv,
		"-c",
		if request.instructions ~= nil and request.instructions ~= ""
			then "developer_instructions=" .. quote(request.instructions)
			else nil
	)
	if mcp ~= nil then
		for _, s in Adapters.parseMcp(mcp, decode, "mcp_servers.") do
			local p = "mcp_servers." .. s.name
			if s.command ~= nil then
				pushFlag(argv, "-c", p .. ".command=" .. quote(s.command))
				pushFlag(argv, "-c", if s.args ~= nil then p .. ".args=" .. tomlList(s.args) else nil)
				pushFlag(argv, "-c", if s.env ~= nil then p .. ".env=" .. tomlTable(s.env) else nil)
			elseif s.url ~= nil then
				pushFlag(argv, "-c", p .. ".url=" .. quote(s.url))
			end
		end
	end
	for _, entry in Schema.optionalTexts(opts.config, label .. ".config") or {} do
		pushFlag(argv, "-c", entry)
	end
	Adapters.pushAll(argv, Schema.optionalTexts(opts.arguments, label .. ".arguments"))
	table.insert(argv, "-")
	return argv
end
local function parse(
	lines: { Services.Line },
	decode: (text: string) -> unknown,
	onEvent: ((event: unknown) -> ())?
): Transcript.Transcript
	local started: { [string]: number? }, counted: { [string]: boolean }, intervals: { { number } } = {}, {}, {}
	local turnAt: number?, prevTurnAt: number?, streamError: string? = nil, nil, nil
	local turnOpen, turnValid, failedTurn, usageSeen, completedTurns = false, true, false, false, 0
	local transcript, timed = Transcript.stream(
		lines,
		decode,
		function(t: Transcript.Transcript, event: unknown, at: number?)
			if onEvent ~= nil then
				onEvent(event)
			end
			local kind = textOf(field(event, "type"))
			if kind == "thread.started" then
				t.session, t.startupSeconds = textOf(field(event, "thread_id")) or t.session, t.startupSeconds or at
			elseif kind == "turn.started" then
				turnValid, turnOpen, turnAt = turnValid and not turnOpen, true, at
			elseif kind == "item.started" or kind == "item.updated" or kind == "item.completed" then
				local item = field(event, "item")
				local id, itemKind =
					textOf(field(item, "id")) or ("line-" .. tostring(t.events)), textOf(field(item, "type"))
				if itemKind ~= nil and TOOL_ITEMS[itemKind] then
					if not counted[id] then
						counted[id], started[id] = true, at
						Transcript.recordTool(
							t,
							if itemKind == "command_execution"
								then "command"
								elseif itemKind == "mcp_tool_call" then ("mcp__%s__%s"):format(
									textOf(field(item, "server")) or "?",
									textOf(field(item, "tool")) or "?"
								)
								else itemKind
						)
					end
					if kind == "item.completed" then
						local status, code = textOf(field(item, "status")), field(item, "exit_code")
						t.toolErrors += if status == "failed"
								or status == "declined"
								or (Schema.finite(code) and code ~= 0)
							then 1
							else 0
						local from = started[id]
						if from ~= nil and at ~= nil then
							table.insert(intervals, { from, math.max(from, at) })
						end
					end
				elseif itemKind == "agent_message" and kind == "item.completed" then
					t.messages += 1
					Transcript.setResult(t, textOf(field(item, "text")))
				end
			elseif kind == "turn.completed" then
				completedTurns, streamError = completedTurns + 1, nil
				if turnOpen and turnAt ~= nil and at ~= nil and at >= turnAt then
					table.insert(t.turnLatencies, at - turnAt)
					if prevTurnAt ~= nil and turnAt >= prevTurnAt then
						table.insert(t.turnIntervals, turnAt - prevTurnAt)
					end
					prevTurnAt = turnAt
				else
					turnValid = false
				end
				turnOpen, turnAt = false, nil
				local usage = field(event, "usage")
				if type(usage) == "table" then
					usageSeen = true
					local c, w =
						nonneg(field(usage, "cached_input_tokens")), nonneg(field(usage, "cache_write_input_tokens"))
					t.usage.input, t.usage.cacheRead, t.usage.cacheCreation, t.usage.output =
						t.usage.input + math.max(0, nonneg(field(usage, "input_tokens")) - c - w),
						t.usage.cacheRead + c,
						t.usage.cacheCreation + w,
						t.usage.output + nonneg(field(usage, "output_tokens"))
				end
			elseif kind == "turn.failed" then
				failedTurn, turnOpen, turnAt = true, false, nil
				Transcript.setResult(t, textOf(field(field(event, "error"), "message")))
			elseif kind == "error" then
				streamError = textOf(field(event, "message")) or streamError
			end
		end
	)
	if failedTurn then
		transcript.status, transcript.subtype = "error", "turn.failed"
	elseif streamError ~= nil then
		transcript.status, transcript.subtype = "error", "error"
		Transcript.setResult(transcript, streamError)
	elseif completedTurns > 0 and not turnOpen then
		transcript.status, transcript.subtype = "success", "success"
	end
	transcript.usageSource, transcript.turns = if usageSeen then "result" else "none", completedTurns
	Transcript.finalize(transcript, timed, intervals, not turnValid)
	return transcript
end

return { arguments = arguments, parse = parse }
