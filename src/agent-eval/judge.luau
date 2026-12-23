--!strict

local Shape = require "../core/shape"

local Adapters = require "./adapters"
local Agy = require "./agy"
local Base64 = require "../codec/base64"
local Codex = require "./codex"
local Media = require "../codec/image"
local Paths = require "../core/path"
local Random = require "../core/random"
local Schema = require "./schema"
local Services = require "./services"

export type Image = { label: string, path: string }
export type Side = { arm: string, run: string, images: { Image } }
export type Comparison = {
	id: string,
	task: string,
	agent: string,
	seed: number,
	device: string,
	deviceText: string,
	brief: string,
	a: Side,
	b: Side,
}
export type Criterion = { id: string, description: string }
export type Rubric = { criteria: { Criterion }, instructions: string? }
export type Choice = "first" | "second" | "tie"
export type Verdict = { criteria: { [string]: Choice }, overall: Choice, confidence: number, reasons: { string } }
export type Part = { text: string?, image: string? }
export type Request = { system: string, parts: { Part }, criteria: { string }? }
export type Reply = { text: string?, error: string?, model: string? }
export type Transport = (request: Request) -> Reply
export type Presentation = {
	first: "a" | "b",
	attempts: number,
	model: string?,
	raw: string?,
	verdict: Verdict?,
	error: string?,
}
export type Judgment = {
	id: string,
	task: string,
	agent: string,
	seed: number,
	device: string,
	a: string,
	b: string,
	status: "judged" | "forfeit" | "skipped" | "failed",
	order: "a-first" | "b-first",
	presentations: { Presentation },
	scoreA: number?,
	criteria: { [string]: number },
	winner: string?,
	consistent: boolean?,
	detail: string?,
}
export type CompareOptions = {
	transport: Transport,
	decode: (text: string) -> unknown,
	rubric: Rubric?,
	seed: number,
	attempts: number?,
	spawn: ((body: () -> ()) -> ())?,
	wait: ((seconds: number) -> ())?,
}
export type AnthropicOptions = {
	request: (request: Services.HttpRequest) -> (Services.HttpResponse?, string?),
	apiKey: string,
	read: (path: string) -> string,
	encode: (value: unknown) -> string,
	decode: (text: string) -> unknown,
	model: string?,
	maxTokens: number?,
	effort: string?,
	url: string?,
	deadlineSeconds: number?,
	maxImageBytes: number?,
}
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
export type Label = { comparison: string, winner: string }
export type Calibration = {
	compared: number,
	agreement: number?,
	kappa: number?,
	categories: { string },
	confusion: { [string]: { [string]: number } },
	unlabeled: { string },
	unjudged: { string },
}

local DEFAULT_MODEL, DEFAULT_CODEX_MODEL, DEFAULT_CODEX_EFFORT = "claude-opus-5-5", "gpt-6.3-astra", "medium"
local DEFAULT_AGY_MODEL, DEFAULT_AGY_EFFORT = "gemini-4-neon-medium", "medium"
local API_URL, API_VERSION, MAX_IMAGE_BYTES = "https://api.anthropic.com/v1/messages", "2023-06-01", 5 * 1024 * 1024
local DEFAULT_RUBRIC: Rubric = {
	criteria = {
		{
			id = "hierarchy",
			description = "Visual hierarchy: the most important content and actions stand out, and grouping and order guide the eye.",
		},
		{ id = "clarity", description = "Clarity: text, icons, values and states are easy to read and to understand." },
		{
			id = "consistency",
			description = "Consistency: spacing, alignment, type sizes, colors and component styles follow one system.",
		},
		{ id = "polish", description = "Polish: no clipped, overlapping, misaligned, placeholder or broken elements." },
		{
			id = "fitness",
			description = "Fitness for the task: the interface supports the player task in the brief completely and directly.",
		},
		{
			id = "device_fit",
			description = "Device fit: layout, target sizes and text sizes suit the stated screen and input.",
		},
	},
}
local CHOICES: { [string]: Choice } = { first = "first", second = "second", tie = "tie" }
local SYSTEM_BASE =
	"You are an expert reviewer of game user interfaces.\nYou compare two interfaces that two different builders made for the same task and the same device.\nYou do not know who made either interface. Judge only what the images show.\nDo not prefer an interface because of its position in the request.\nReply with only one JSON object. Do not write prose or a code fence."
local checkedString, field = Shape.checkedString, Schema.field

local function choice(v: unknown, label: string): Choice
	return Schema.enum(v, label, CHOICES, "must be first, second or tie")
end
local function parseVerdict(text: string, rubric: Rubric, decode: (text: string) -> unknown): (Verdict?, string?)
	local ok, result = pcall(function(): Verdict
		local trimmed = string.match(text, "^%s*(.-)%s*$") or text
		local body = string.match(trimmed, "^```[%w]*%s*\n(.-)\n%s*```$") or trimmed
		Schema.expect(
			string.sub(body, 1, 1) == "{" and string.sub(body, -1) == "}",
			"verdict",
			"must be exactly one JSON object"
		)
		local decoded, value = pcall(decode, body)
		Schema.expect(decoded, "verdict", "is not valid JSON")
		local raw = Schema.record(value, "verdict")
		Schema.only(raw, "verdict", { "criteria", "overall", "confidence", "reasons" })
		local criteriaRaw, ids: { string }, criteria: { [string]: Choice } =
			Schema.record(raw.criteria, "verdict.criteria"), {}, {}
		for i, c in rubric.criteria do
			ids[i] = c.id
		end
		Schema.only(criteriaRaw, "verdict.criteria", ids)
		for _, id in ids do
			criteria[id] = choice(criteriaRaw[id], "verdict.criteria." .. id)
		end
		local confidence = Schema.number(raw.confidence, "verdict.confidence", 0)
		Schema.expect(confidence <= 1, "verdict.confidence", "must be at most 1")
		local reasons = Schema.texts(raw.reasons, "verdict.reasons")
		Schema.expect(#reasons >= 1 and #reasons <= 10, "verdict.reasons", "must hold 1 to 10 reasons")
		return {
			criteria = criteria,
			overall = choice(raw.overall, "verdict.overall"),
			confidence = confidence,
			reasons = reasons,
		}
	end)
	return if ok then result else nil, if ok then nil else tostring(result)
end
local function request(comparison: Comparison, first: Side, second: Side, rubric: Rubric): Request
	local criteriaLines: { string }, formatFields: { string }, ids: { string } = {}, {}, {}
	for i, c in rubric.criteria do
		criteriaLines[i], formatFields[i], ids[i] =
			("- %s: %s"):format(c.id, c.description), ('"%s": "first" | "second" | "tie"'):format(c.id), c.id
	end
	local parts: { Part } = {
		{
			text = ("Task brief:\n%s\n\nDevice: %s\n\nCriteria:\n%s"):format(
				comparison.brief,
				comparison.deviceText,
				table.concat(criteriaLines, "\n")
			),
		},
	}
	for i, side in { first, second } do
		local name = if i == 1 then "first" else "second"
		if #side.images == 0 then
			table.insert(parts, { text = ("The %s interface has no screenshots."):format(name) })
		end
		for _, image in side.images do
			table.insert(parts, { text = ("The %s interface, screen %q:"):format(name, image.label) })
			table.insert(parts, { image = image.path })
		end
	end
	table.insert(parts, {
		text = ('Compare the first and the second interface on each criterion and overall. Reply with this JSON shape: {"criteria": {%s}, "overall": "first" | "second" | "tie", "confidence": <number from 0 to 1>, "reasons": [<1 to 5 short strings>]}'):format(
			table.concat(formatFields, ", ")
		),
	})
	return {
		system = if rubric.instructions ~= nil then SYSTEM_BASE .. "\n" .. rubric.instructions else SYSTEM_BASE,
		parts = parts,
		criteria = ids,
	}
end
local function score(p: Presentation, v: Choice): number
	return if v == "tie" then 0.5 elseif (v == "first") == (p.first == "a") then 1 else 0
end
local function compare(comparison: Comparison, options: CompareOptions): Judgment
	local rubric = options.rubric or DEFAULT_RUBRIC
	local aFirst = Random.generator(Random.derive(options.seed, comparison.id)).next() < 0.5
	local judgment: Judgment = {
		id = comparison.id,
		task = comparison.task,
		agent = comparison.agent,
		seed = comparison.seed,
		device = comparison.device,
		a = comparison.a.arm,
		b = comparison.b.arm,
		status = "failed",
		order = if aFirst then "a-first" else "b-first",
		presentations = {},
		criteria = {},
	}
	local aEmpty, bEmpty = #comparison.a.images == 0, #comparison.b.images == 0
	if aEmpty or bEmpty then
		if aEmpty and bEmpty then
			judgment.status, judgment.detail = "skipped", "neither run produced screenshots"
			return judgment
		end
		local scoreA = if aEmpty then 0 else 1
		judgment.status, judgment.scoreA, judgment.winner =
			"forfeit", scoreA, if aEmpty then comparison.b.arm else comparison.a.arm
		judgment.detail = ("%s produced no screenshots"):format(if aEmpty then comparison.a.arm else comparison.b.arm)
		for _, c in rubric.criteria do
			judgment.criteria[c.id] = scoreA
		end
		return judgment
	end
	local attempts, orders: { "a" | "b" } = options.attempts or 2, if aFirst then { "a", "b" } else { "b", "a" }
	judgment.presentations = Services.parallelMap(
		orders,
		2,
		options.spawn,
		options.wait,
		function(_, firstSide: "a" | "b"): Presentation
			local p: Presentation = { first = firstSide, attempts = 0 }
			local built = request(
				comparison,
				if firstSide == "a" then comparison.a else comparison.b,
				if firstSide == "a" then comparison.b else comparison.a,
				rubric
			)
			for _ = 1, attempts do
				p.attempts += 1
				local called, reply = pcall(options.transport, built)
				if not called then
					p.error = tostring(reply)
				else
					p.model = reply.model or p.model
					if reply.text == nil then
						p.error = reply.error or "the judge returned no text"
					else
						p.raw = reply.text
						local verdict, problem = parseVerdict(reply.text, rubric, options.decode)
						if verdict ~= nil then
							p.verdict, p.error = verdict, nil
							break
						end
						p.error = problem
					end
				end
			end
			return p
		end
	)
	local scoreSum, scoreCount, firstScore: number?, criteriaSums: { [string]: number } = 0, 0, nil, {}
	for _, p in judgment.presentations do
		local v = p.verdict
		if v ~= nil then
			local s = score(p, v.overall)
			firstScore, scoreSum, scoreCount = firstScore or s, scoreSum + s, scoreCount + 1
			for _, c in rubric.criteria do
				criteriaSums[c.id] = (criteriaSums[c.id] or 0) + score(p, v.criteria[c.id])
			end
		end
	end
	if scoreCount == 0 then
		judgment.detail = "no presentation returned a valid verdict"
		return judgment
	end
	local scoreA = scoreSum / scoreCount
	judgment.status, judgment.scoreA = "judged", scoreA
	for id, total in criteriaSums do
		judgment.criteria[id] = total / scoreCount
	end
	judgment.winner = if scoreA > 0.5 then comparison.a.arm elseif scoreA < 0.5 then comparison.b.arm else "tie"
	if scoreCount == 2 then
		judgment.consistent = firstScore == (scoreSum - assert(firstScore))
	else
		judgment.detail = "one presentation failed, so position bias is not controlled"
	end
	return judgment
end
local function anthropic(options: AnthropicOptions): Transport
	assert(type(options.apiKey) == "string" and options.apiKey ~= "", "the Messages transport needs an API key")
	local model, limit = options.model or DEFAULT_MODEL, options.maxImageBytes or MAX_IMAGE_BYTES
	return function(input: Request): Reply
		local content: { { [string]: unknown } } = {}
		for _, part in input.parts do
			if part.text ~= nil then
				local block: { [string]: unknown } = { type = "text", text = part.text }
				table.insert(content, block)
			elseif part.image ~= nil then
				local bytes = options.read(part.image)
				local kind = Media.mediaType(bytes)
				if kind == nil then
					return { error = ("%s is not a PNG, JPEG, GIF or WebP image"):format(part.image) }
				elseif #bytes > limit then
					return { error = ("%s has %d bytes, above the limit of %d"):format(part.image, #bytes, limit) }
				end
				local block: { [string]: unknown } =
					{ type = "image", source = { type = "base64", media_type = kind, data = Base64.encode(bytes) } }
				table.insert(content, block)
			end
		end
		local response, problem = options.request {
			url = options.url or API_URL,
			method = "POST",
			headers = {
				["content-type"] = "application/json",
				["x-api-key"] = options.apiKey,
				["anthropic-version"] = API_VERSION,
			},
			body = options.encode {
				model = model,
				max_tokens = options.maxTokens or 16000,
				system = input.system,
				messages = { { role = "user", content = content } },
				output_config = if options.effort ~= nil then { effort = options.effort } else nil,
			},
			deadlineSeconds = options.deadlineSeconds or 300,
		}
		if response == nil then
			return { text = nil, error = problem or "the request was not answered", model = nil }
		end
		local decoded, value = pcall(options.decode, response.body)
		if response.status ~= 200 then
			local msg = if decoded then field(field(value, "error"), "message") else nil
			return {
				error = ("HTTP %d: %s"):format(
					response.status,
					if type(msg) == "string" then msg else string.sub(response.body, 1, 300)
				),
			}
		elseif not decoded then
			return { text = nil, error = "the response is not JSON", model = nil }
		end
		local served = Schema.textOf(field(value, "model"))
		if field(value, "stop_reason") == "refusal" then
			return { text = nil, error = "the model refused the request", model = served }
		end
		local texts: { string } = {}
		for _, block in Schema.items(field(value, "content")) do
			if field(block, "type") == "text" and type(field(block, "text")) == "string" then
				table.insert(texts, checkedString(field(block, "text")))
			end
		end
		return if #texts > 0
			then { text = table.concat(texts, "\n"), error = nil, model = served }
			else { text = nil, error = "the response has no text block", model = served }
	end
end
local function verdictSchema(criteria: { string }?): { [string]: unknown }
	local ids: { string } = criteria or {}
	if criteria == nil then
		for i, c in DEFAULT_RUBRIC.criteria do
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
	prepare: (string, string, { string }, Request) -> ({ string }, string),
	finish: (string, Services.Execution) -> Reply
): Transport
	local sequence = 0
	return function(input: Request): Reply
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
local function claudeCli(options: CliOptions): Transport
	return cliTransport(options, false, nil, nil, function(_, promptFile, _, input)
		local argv: { string } = table.clone(options.command or { "claude" })
		Adapters.pushAll(argv, {
			"-p",
			"--output-format",
			"json",
			"--model",
			options.model or DEFAULT_MODEL,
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
			then { text = result, error = nil, model = options.model or DEFAULT_MODEL }
			else { text = nil, error = "the judge command returned no result text", model = nil }
	end)
end
local function codexCli(options: CodexCliOptions): Transport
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
local function agyCli(options: AgyCliOptions): Transport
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
local function decodeLabels(value: unknown): { Label }
	local raw = Schema.record(value, "labels")
	Schema.only(raw, "labels", { "schemaVersion", "labels" })
	Schema.expect(raw.schemaVersion == 1, "labels.schemaVersion", "must be 1")
	local seen: { [string]: boolean } = {}
	return Schema.each(
		raw.labels,
		"labels.labels",
		{ "comparison", "winner", "labeler", "note" },
		function(entry, w): Label
			local comparison = Schema.text(entry.comparison, w .. ".comparison")
			Schema.uniqueKey(seen, comparison, w .. ".comparison")
			return { comparison = comparison, winner = Schema.text(entry.winner, w .. ".winner") }
		end
	)
end
local function calibrate(judgments: { Judgment }, labels: { Label }): Calibration
	local byId: { [string]: Judgment }, labeled: { [string]: boolean }, catSet: { [string]: boolean } = {}, {}, {}
	for _, j in judgments do
		if j.status == "judged" and j.winner ~= nil then
			byId[j.id] = j
		end
	end
	local hCounts: { [string]: number }, jCounts: { [string]: number }, compared, agreed = {}, {}, 0, 0
	local cal: Calibration = { compared = 0, categories = {}, confusion = {}, unlabeled = {}, unjudged = {} }
	for _, label in labels do
		labeled[label.comparison] = true
		local j = byId[label.comparison]
		if j == nil then
			table.insert(cal.unjudged, label.comparison)
		else
			local h, g = label.winner, checkedString(j.winner)
			compared, agreed, catSet[h], catSet[g] = compared + 1, agreed + (if h == g then 1 else 0), true, true
			hCounts[h], jCounts[g] = (hCounts[h] or 0) + 1, (jCounts[g] or 0) + 1
			local row = cal.confusion[h] or {}
			row[g], cal.confusion[h] = (row[g] or 0) + 1, row
		end
	end
	for _, j in judgments do
		if j.status == "judged" and not labeled[j.id] then
			table.insert(cal.unlabeled, j.id)
		end
	end
	table.sort(cal.unlabeled)
	table.sort(cal.unjudged)
	cal.compared = compared
	if compared == 0 then
		return cal
	end
	cal.categories = Schema.sortedKeys(catSet)
	local observed, expected = agreed / compared, 0
	for _, c in cal.categories do
		expected += ((hCounts[c] or 0) / compared) * ((jCounts[c] or 0) / compared)
	end
	cal.agreement, cal.kappa = observed, if expected < 1 then (observed - expected) / (1 - expected) else nil
	return cal
end
local function decodeRubric(value: unknown, label: string): Rubric?
	if Schema.absent(value) then
		return nil
	end
	local raw, seen: { [string]: boolean } = Schema.record(value, label), {}
	Schema.only(raw, label, { "instructions", "criteria" })
	local criteria = Schema.each(
		raw.criteria,
		label .. ".criteria",
		{ "id", "description" },
		function(item, w): Criterion
			local id = Schema.identifier(item.id, w .. ".id")
			Schema.uniqueKey(seen, id, label .. ".criteria")
			return { id = id, description = Schema.text(item.description, w .. ".description") }
		end
	)
	Schema.expect(#criteria > 0, label .. ".criteria", "must hold at least one criterion")
	return { criteria = criteria, instructions = Schema.optionalText(raw.instructions, label .. ".instructions") }
end

return {
	DEFAULT_MODEL = DEFAULT_MODEL,
	decodeRubric = decodeRubric,
	DEFAULT_CODEX_MODEL = DEFAULT_CODEX_MODEL,
	DEFAULT_CODEX_EFFORT = DEFAULT_CODEX_EFFORT,
	DEFAULT_AGY_MODEL = DEFAULT_AGY_MODEL,
	DEFAULT_AGY_EFFORT = DEFAULT_AGY_EFFORT,
	DEFAULT_RUBRIC = DEFAULT_RUBRIC,
	choice = choice,
	parseVerdict = parseVerdict,
	request = request,
	compare = compare,
	anthropic = anthropic,
	claudeCli = claudeCli,
	codexCli = codexCli,
	agyCli = agyCli,
	decodeLabels = decodeLabels,
	calibrate = calibrate,
}
