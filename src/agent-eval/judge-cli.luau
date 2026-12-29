--!strict

local Adapters = require "./adapters"
local Agy = require "./agy"
local Codex = require "./codex"
local Judge = require "./judge"
local Paths = require "../core/path"
local Schema = require "./schema"
local Services = require "./services"

export type CliOptions = {
	execute: (command: Services.Command) -> Services.Execution,
	files: Services.Files,
	directory: string,
	decode: (text: string) -> unknown,
	model: string?,
	effort: string?,
	command: { string }?,
	deadlineSeconds: number?,
}
export type CodexCliOptions = CliOptions & { encode: (value: unknown) -> string }
export type AgyCliOptions = CliOptions & { encode: (value: unknown) -> string }

local DEFAULT_CODEX_MODEL, DEFAULT_CODEX_EFFORT = "gpt-6.3-astra", "medium"
local DEFAULT_AGY_MODEL, DEFAULT_AGY_EFFORT = "gemini-4-neon-medium", "medium"
local field = Schema.field

local function verdictSchema(criteria: { string }?): { [string]: unknown }
	local ids: { string } = criteria or {}
	if criteria == nil then
		for i, c in Judge.DEFAULT_RUBRIC.criteria do
			ids[i] = c.id
		end
	end
	local choiceSchema, props: { [string]: unknown } = { type = "string", enum = { "first", "second", "tie" } }, {}
	for _, id in ids do
		props[id] = choiceSchema
	end
	return {
		type = "object",
		additionalProperties = false,
		required = { "criteria", "overall", "confidence", "reasons" },
		properties = {
			criteria = { type = "object", additionalProperties = false, properties = props, required = ids },
			overall = choiceSchema,
			confidence = { type = "number", minimum = 0, maximum = 1 },
			reasons = { type = "array", minItems = 1, maxItems = 5, items = { type = "string" } },
		},
	}
end
local function cliTransport(
	options: CliOptions,
	stamp: boolean,
	errModel: string?,
	encode: ((unknown) -> string)?,
	prepare: (string, string, { string }, Judge.Request) -> ({ string }, string),
	finish: (string, Services.Execution) -> Judge.Reply
): Judge.Transport
	local sequence = 0
	return function(input: Judge.Request): Judge.Reply
		sequence += 1
		local dir = Paths.join(options.directory, ("request-%d"):format(sequence))
		if options.files.exists(dir) then
			options.files.remove(dir)
		end
		options.files.makeDirectory(dir)
		local lines: { string }, images: { string } = {}, {}
		for _, part in input.parts do
			if part.text ~= nil then
				table.insert(lines, part.text)
			elseif part.image ~= nil then
				local name = ("image-%02d%s"):format(
					#images + 1,
					string.lower(string.match(part.image, "(%.[%w]+)$") or ".png")
				)
				options.files.copy(part.image, Paths.join(dir, name))
				table.insert(images, "./" .. name)
				table.insert(lines, ("Read the image file ./%s."):format(name))
			end
		end
		local promptFile = Paths.join(dir, "prompt.md")
		options.files.write(promptFile, table.concat(lines, "\n\n"))
		if encode ~= nil then
			options.files.write(Paths.join(dir, "schema.json"), encode(verdictSchema(input.criteria)))
		end
		local argv, inputPath = prepare(dir, promptFile, images, input)
		local exec = options.execute {
			argv = argv,
			cwd = dir,
			input = inputPath,
			deadlineSeconds = options.deadlineSeconds or 600,
			stamp = stamp,
			scratch = dir,
		}
		if stamp then
			local events: { string } = {}
			for i, l in exec.lines do
				events[i] = l.text
			end
			options.files.write(
				Paths.join(dir, "events.jsonl"),
				if #events > 0 then table.concat(events, "\n") .. "\n" else exec.stdout
			)
		else
			options.files.write(Paths.join(dir, "stdout.json"), exec.stdout)
		end
		options.files.write(Paths.join(dir, "stderr.txt"), exec.stderr)
		if not exec.started then
			return { error = exec.detail or "the judge command did not start", model = errModel }
		elseif exec.timedOut then
			return { error = "the judge command timed out", model = errModel }
		elseif stamp and exec.exitcode ~= 0 then
			return {
				error = ("the judge command failed (exit %d): %s"):format(
					exec.exitcode,
					string.sub(exec.stderr, 1, 300)
				),
				model = errModel,
			}
		end
		return finish(dir, exec)
	end
end
local function claudeCli(options: CliOptions): Judge.Transport
	return cliTransport(options, false, nil, nil, function(_, promptFile, _, input)
		local argv: { string } = table.clone(options.command or { "claude" })
		Adapters.pushAll(argv, {
			"-p",
			"--output-format",
			"json",
			"--model",
			options.model or Judge.DEFAULT_MODEL,
			"--tools",
			"Read",
			"--permission-mode",
			"bypassPermissions",
			"--strict-mcp-config",
			"--setting-sources",
			"project",
			"--no-session-persistence",
			"--append-system-prompt",
			input.system,
		})
		if options.effort ~= nil and options.effort ~= "" then
			Adapters.pushFlag(argv, "--effort", options.effort)
		end
		return argv, promptFile
	end, function(_, exec)
		local decoded, value = pcall(options.decode, exec.stdout)
		if not decoded then
			return {
				error = ("the judge command printed no JSON (exit %d): %s"):format(
					exec.exitcode,
					string.sub(exec.stderr, 1, 300)
				),
			}
		end
		local result = field(value, "result")
		if field(value, "is_error") == true then
			return { error = "the judge command failed: " .. (if type(result) == "string" then result else "no detail") }
		end
		return if type(result) == "string"
			then { text = result, error = nil, model = options.model or Judge.DEFAULT_MODEL }
			else { text = nil, error = "the judge command returned no result text", model = nil }
	end)
end
local function codexCli(options: CodexCliOptions): Judge.Transport
	local model, effort = options.model or DEFAULT_CODEX_MODEL, options.effort or DEFAULT_CODEX_EFFORT
	return cliTransport(options, true, model, options.encode, function(dir, promptFile, images, input)
		local extra =
			{ "--ignore-user-config", "--output-schema", "./schema.json", "--output-last-message", "./answer.json" }
		for _, image in images do
			Adapters.pushFlag(extra, "--image", image)
		end
		return Codex.arguments({
			workspace = dir,
			model = model,
			instructions = input.system
				.. "\nUse only the attached images and the prompt. Do not use tools or inspect other files.",
			options = { command = options.command, effort = effort, sandbox = "read-only", arguments = extra },
		}, nil, options.decode),
			promptFile
	end, function(dir, exec)
		local otherItem = false
		local t = Codex.parse(
			if #exec.lines > 0 then exec.lines else Services.lines(exec.stdout),
			options.decode,
			function(event: unknown)
				local k = field(event, "type")
				if k == "item.started" or k == "item.updated" or k == "item.completed" then
					local ik = field(field(event, "item"), "type")
					otherItem = otherItem or (ik ~= "agent_message" and ik ~= "reasoning" and ik ~= "error")
				end
			end
		)
		if t.toolCalls > 0 or otherItem then
			return { error = "the judge command used tools; the blind presentation is invalid", model = model }
		elseif t.status ~= "success" or t.malformed > 0 then
			return { error = "the judge command did not complete a turn", model = model }
		end
		local answer = Paths.join(dir, "answer.json")
		return if options.files.exists(answer)
			then { text = options.files.read(answer), model = model }
			else { error = "the judge command returned no result text", model = model }
	end)
end
local function withinNeutral(directory: string, target: string): boolean
	local cleaned = Paths.normalize(target)
	if cleaned == "" then
		return false
	end
	for segment in string.gmatch(cleaned, "[^/]+") do
		if segment == ".." then
			return false
		end
	end
	if not Paths.absolute(cleaned) then
		return true
	end
	local base, resolved =
		string.lower(Paths.collapse(Paths.normalize(directory))), string.lower(Paths.collapse(cleaned))
	return resolved == base or string.sub(resolved, 1, #base + 1) == base .. "/"
end
local function agyCli(options: AgyCliOptions): Judge.Transport
	local model, effort = options.model or DEFAULT_AGY_MODEL, options.effort or DEFAULT_AGY_EFFORT
	return cliTransport(options, true, model, options.encode, function(dir, promptFile, _, input)
		local promptJsonl = Paths.join(dir, "prompt.jsonl")
		options.files.write(promptJsonl, Agy.userMessage(options.files.read(promptFile)))
		return Agy.prepare({
			workspace = dir,
			model = model,
			instructions = input.system
				.. "\nRead only the listed image files in the current directory with read_file. Do not access any other files or tools.",
			options = {
				command = options.command,
				effort = effort,
				agent = "eval-judge",
				tools = { "read_file" },
				disableSlashCommands = true,
				arguments = { "--json-schema", "./schema.json" },
			},
		}, nil, options.files, options.encode, options.decode),
			promptJsonl
	end, function(dir, exec)
		local structured: unknown, violation: string? = nil, nil
		local t = Agy.parse(
			if #exec.lines > 0 then exec.lines else Services.lines(exec.stdout),
			options.decode,
			function(event: unknown)
				if violation ~= nil then
					return
				end
				local k = field(event, "event")
				if k == "step_update" then
					local u = field(event, "step_update")
					if field(u, "step_type") == "tool" then
						local info = field(u, "tool_info")
						local tn = field(u, "tool_name") or field(info, "name")
						if tn ~= "read_file" and tn ~= "finish" then
							violation = "the judge command used disallowed tools; the blind presentation is invalid"
						elseif tn == "read_file" then
							local p = field(info, "parameters")
							local target = field(p, "Path") or field(p, "path")
							if type(target) ~= "string" or not withinNeutral(dir, target) then
								violation =
									"the judge command read outside its neutral directory; the blind presentation is invalid"
							end
						end
					end
				elseif k == "result" then
					local out = field(field(event, "result"), "structured_output")
					structured = if type(out) == "table" then out else structured
				end
			end
		)
		if violation ~= nil then
			return { error = violation, model = model }
		elseif t.status ~= "success" or t.malformed > 0 then
			return { error = "the judge command did not complete a turn", model = model }
		end
		local text: string? = if structured ~= nil then options.encode(structured) else t.result
		if text == nil or text == "" then
			return { error = "the judge command returned no result text", model = model }
		end
		options.files.write(Paths.join(dir, "answer.json"), text)
		return { text = text, model = model }
	end)
end

return {
	DEFAULT_CODEX_MODEL = DEFAULT_CODEX_MODEL,
	DEFAULT_CODEX_EFFORT = DEFAULT_CODEX_EFFORT,
	DEFAULT_AGY_MODEL = DEFAULT_AGY_MODEL,
	DEFAULT_AGY_EFFORT = DEFAULT_AGY_EFFORT,
	claudeCli = claudeCli,
	codexCli = codexCli,
	agyCli = agyCli,
}
