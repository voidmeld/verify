--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect, throws = Test.describe, Test.it, Test.expect, Brief.throws

local E = require "../src/agent-eval"
local JudgeTypes = require "../src/agent-eval/judge"
local F = require "./agent-eval-fakes"
local P = require("../src/lute").parse
local W = require "../src/lute/wire"

local J, PNG, enc, flag, cmp, verdict = E.judge, F.PNG, F.json, F.flag, F.comparison, F.verdict
local PAIR = cmp({ "/a.png" }, { "/b.png" })
local AUTH = cmp({ "/author/treatment/main.png" }, { "/author/baseline/main.png" })
local FIT: JudgeTypes.Rubric = { criteria = { { id = "fit", description = "Fit" } } }

local function firstImg(req: E.JudgeRequest): string
	for _, p in req.parts do
		if p.image ~= nil then
			return p.image
		end
	end
	return ""
end

local function neutralFiles(): F.Memory
	local mem = F.memory()
	mem.put("/author/treatment/main.png", PNG .. "a")
	mem.put("/author/baseline/main.png", PNG .. "b")
	return mem
end

local function agyTool(name: string, params: { [string]: unknown }): string
	local info = { name = name, parameters = params }
	return enc {
		event = "step_update",
		step_update = { step_index = 1, state = "DONE", step_type = "tool", tool_name = name, tool_info = info },
	}
end

describe("agent evaluation judge", function()
	it("hashes and generates bounded integers deterministically", function()
		expect({ E.random.hash "a", E.random.hash "foobar" }):toEqual { 0xe40c292c, 0xbf9cf968 }
		local a, b = E.random.generator(42), E.random.generator(42)
		for _ = 1, 50 do
			local v = a.integer(1, 6)
			expect({ v == b.integer(1, 6), v >= 1 and v <= 6 }):toEqual { true, true }
		end
	end)

	it("accepts only a strict verdict object", function()
		local r = J.DEFAULT_RUBRIC
		local ok1, ok2 =
			J.parseVerdict(verdict "first", r, P), J.parseVerdict("```json\n" .. verdict "tie" .. "\n```", r, P)
		expect({ ok1 ~= nil and ok1.overall == "first", ok2 ~= nil and ok2.overall == "tie" }):toEqual { true, true }
		local function bad(text: string): string
			local v, why = J.parseVerdict(text, r, P)
			expect(v):toBe(nil)
			return assert(why)
		end
		expect(bad("Here it is: " .. verdict "first")):toContain "exactly one JSON object"
		local cases: { { unknown } } = {
			{ true, "polish", nil, "verdict.criteria.polish" },
			{ true, "polish", "left", "first, second or tie" },
			{ false, "extra", 1, 'unknown field "extra"' },
			{ false, "confidence", 2, "at most 1" },
			{ false, "reasons", {}, "1 to 10 reasons" },
		}
		for _, c in cases do
			local raw = W.record(P(verdict "first"))
			local crit = W.record(raw.criteria)
			raw.criteria = crit
			local tgt = if c[1] == true then crit else raw
			tgt[tostring(c[2])] = c[3]
			expect(bad(enc(raw))):toContain(tostring(c[4]))
		end
	end)

	it("cancels position bias by judging both orders", function()
		local calls = 0
		local b = J.compare(PAIR, {
			transport = function()
				calls += 1
				return { text = verdict "first", model = "judge" }
			end,
			decode = P,
			seed = 3,
		})
		expect({ calls, b.status, b.scoreA, b.winner, b.consistent }):toEqual { 2, "judged", 0.5, "tie", false }
		expect({ b.presentations[1].first ~= b.presentations[2].first, b.presentations[1].model }):toEqual {
			true,
			"judge",
		}
		local pref: E.JudgeTransport = function(req)
			return { text = verdict(if firstImg(req) == "/b.png" then "first" else "second") }
		end
		local c = J.compare(PAIR, { transport = pref, decode = P, seed = 3 })
		expect({ c.winner, c.scoreA, c.consistent, c.criteria.hierarchy }):toEqual { "baseline", 0, true, 0 }
		expect(J.compare(PAIR, { transport = pref, decode = P, seed = 3 }).order):toBe(c.order)
		local seen: { [string]: boolean } = {}
		for seed = 1, 20 do
			seen[J.compare(PAIR, { transport = pref, decode = P, seed = seed }).order] = true
		end
		expect(seen["a-first"] and seen["b-first"]):toBe(true)
	end)

	it("retries an invalid verdict and keeps a partial judgment explicit", function()
		local n = 0
		local j = J.compare(PAIR, {
			transport = function()
				n += 1
				if n == 1 then
					return { text = "I prefer the first one." }
				end
				return if n >= 3 then { error = "HTTP 529: overloaded" } else { text = verdict "first" }
			end,
			decode = P,
			seed = 1,
			attempts = 2,
		})
		local p1, p2 = j.presentations[1], j.presentations[2]
		expect({ j.status, p1.attempts, p1.verdict ~= nil, p2.verdict == nil }):toEqual { "judged", 2, true, true }
		expect({ p2.error, j.consistent == nil }):toEqual { "HTTP 529: overloaded", true }
		expect(j.detail):toContain "position bias is not controlled"
		local bad = J.compare(PAIR, {
			transport = function()
				error("socket closed", 0)
			end,
			decode = P,
			seed = 1,
		})
		expect({ bad.status, bad.presentations[1].error }):toEqual { "failed", "socket closed" }
	end)

	it("awards a forfeit when one side has no screenshots", function()
		local never: E.JudgeTransport = function()
			error("the judge must not run", 0)
		end
		local f = J.compare(cmp({ "/a.png" }, {}), { transport = never, decode = P, seed = 1 })
		local e = J.compare(cmp({}, {}), { transport = never, decode = P, seed = 1 })
		expect({ f.status, f.winner, f.scoreA, e.status, e.winner == nil, e.scoreA == nil }):toEqual {
			"forfeit",
			"treatment",
			1,
			"skipped",
			true,
			true,
		}
	end)

	it("sends base64 images to the Messages API and reads the text reply", function()
		local sent: { E.HttpRequest } = {}
		local c1 = { { type = "text", text = verdict "second" } }
		local reply: E.HttpResponse =
			{ status = 200, body = enc { model = "claude-opus-5-5", stop_reason = "end_turn", content = c1 } }
		local tr = J.anthropic {
			request = function(req: E.HttpRequest): (E.HttpResponse?, string?)
				sent[#sent + 1] = req
				return reply, nil
			end,
			apiKey = "test-key",
			read = function(p: string): string
				return if p == "/not-image.txt" then "plain text" else PNG
			end,
			encode = enc,
			decode = P,
			effort = "high",
		}
		local req: E.JudgeRequest = { system = "system text", parts = { { text = "look" }, { image = "/a.png" } } }
		local ans, h = tr(req), sent[1].headers
		expect({ ans.text, ans.model, sent[1].url, sent[1].method }):toEqual {
			verdict "second",
			"claude-opus-5-5",
			"https://api.anthropic.com/v1/messages",
			"POST",
		}
		expect({ h["x-api-key"], h["anthropic-version"] }):toEqual { "test-key", "2023-06-01" }
		local body = W.record(P(assert(sent[1].body)))
		expect({ body.model, body.max_tokens, body.system, body.output_config }):toEqual {
			"claude-opus-5-5",
			16000,
			"system text",
			{ effort = "high" },
		}
		local content = W.array(W.record(W.array(body.messages)[1]).content)
		local img = { type = "base64", media_type = "image/png", data = E.base64.encode(PNG) }
		expect(content):toEqual { { type = "text", text = "look" }, { type = "image", source = img } }
		reply = { status = 400, body = enc { error = { type = "invalid_request_error", message = "bad image" } } }
		expect(tr(req).error):toBe "HTTP 400: bad image"
		reply = { status = 200, body = enc { model = "m", stop_reason = "refusal", content = {} } }
		expect(tr(req).error):toBe "the model refused the request"
		local before = #sent
		expect(tr({ system = "s", parts = { { image = "/not-image.txt" } } }).error):toContain "is not a PNG"
		expect(#sent):toBe(before)
	end)

	it("hands neutral image copies to the Claude Code command", function()
		local mem, seen: { E.Command } = F.memory(), {}
		mem.put("/runs/treatment/main.png", PNG)
		local ans = J.claudeCli {
			execute = function(cmd: E.Command): E.Execution
				seen[#seen + 1] = cmd
				return F.exec(enc { type = "result", is_error = false, result = verdict "tie" })
			end,
			files = mem.files,
			directory = "/judge",
			decode = P,
			effort = "medium",
		} { system = "system text", parts = { { text = "look" }, { image = "/runs/treatment/main.png" } } }
		local prompt, argv = mem.files.read "/judge/request-1/prompt.md", seen[1].argv
		expect({ ans.text, (mem.files.read "/judge/request-1/image-01.png") }):toEqual { verdict "tie", PNG }
		expect({ seen[1].cwd, seen[1].input, prompt:find("treatment", 1, true) == nil }):toEqual {
			"/judge/request-1",
			"/judge/request-1/prompt.md",
			true,
		}
		expect(prompt):toContain "./image-01.png"
		expect({ flag(argv, "--tools"), flag(argv, "--model"), flag(argv, "--effort"), flag(argv, "--setting-sources") }):toEqual {
			"Read",
			"claude-opus-5-5",
			"medium",
			"project",
		}
	end)

	it("attaches neutral Codex images in both presentation orders with the rubric schema", function()
		local mem, seen: { E.Command }, firsts: { string } = neutralFiles(), {}, {}
		expect({ J.DEFAULT_CODEX_MODEL, J.DEFAULT_AGY_MODEL }):toEqual { "gpt-6.3-astra", "gemini-4-neon-medium" }
		local tr = J.codexCli {
			files = mem.files,
			directory = "/neutral",
			encode = enc,
			decode = P,
			model = "gpt-6.3-astra",
			effort = "medium",
			command = { "codex-fixture" },
			deadlineSeconds = 23,
			execute = function(cmd: E.Command): E.Execution
				seen[#seen + 1] = cmd
				local dir = assert(cmd.cwd)
				firsts[#firsts + 1] = mem.files.read(dir .. "/image-01.png")
				expect(mem.files.read(dir .. "/prompt.md")):toContain "./image-02.png"
				local schema = W.record(P(mem.files.read(dir .. "/schema.json")))
				expect(W.record(W.record(schema.properties).criteria).required):toEqual { "fit" }
				local okJson = enc { criteria = { fit = "tie" }, overall = "tie", confidence = 1, reasons = { "same" } }
				mem.files.write(dir .. "/answer.json", okJson)
				return F.exec '{"type":"turn.started"}\n{"type":"turn.completed"}\n'
			end,
		}
		local res = J.compare(AUTH, { transport = tr, decode = P, seed = 2, attempts = 1, rubric = FIT })
		expect({ res.status, res.consistent, #seen, firsts[1] ~= firsts[2] }):toEqual { "judged", true, 2, true }
		for _, cmd in seen do
			local argv, joined, imgs: { string } = cmd.argv, table.concat(cmd.argv, " "), {}
			expect({ joined:find("/author", 1, true) == nil, argv[1], flag(argv, "--sandbox"), cmd.deadlineSeconds }):toEqual {
				true,
				"codex-fixture",
				"read-only",
				23,
			}
			expect(joined):toContain 'model_reasoning_effort="medium"'
			for _, f in { "--ignore-user-config", "--ephemeral", "--output-schema", "--output-last-message" } do
				expect(table.find(argv, f) ~= nil):toBe(true)
			end
			for i, a in argv do
				if a == "--image" then
					imgs[#imgs + 1] = argv[i + 1]
				end
			end
			expect(imgs):toEqual { "./image-01.png", "./image-02.png" }
		end
	end)

	local codexOut: { [string]: string } = {
		tools = '{"type":"item.completed","item":{"id":"1","type":"command_execution"}}\n{"type":"turn.completed"}\n',
		["unknown-tool"] = '{"type":"item.completed","item":{"id":"1","type":"image_view"}}\n{"type":"turn.completed"}\n',
		incomplete = '{"type":"turn.started"}\n',
	}
	for _, mode in { "not-started", "timeout", "exit", "tools", "unknown-tool", "incomplete", "missing", "invalid" } do
		it("rejects Codex judge " .. mode, function()
			local mem = F.memory()
			local reply = J.codexCli {
				files = mem.files,
				directory = "/neutral",
				encode = enc,
				decode = P,
				execute = function(cmd: E.Command): E.Execution
					if mode ~= "missing" then
						mem.files.write(
							assert(cmd.cwd) .. "/answer.json",
							if mode == "invalid" then "{}" else verdict "tie"
						)
					end
					local out = codexOut[mode] or '{"type":"turn.started"}\n{"type":"turn.completed"}\n'
					return F.exec(
						out,
						mode ~= "not-started",
						mode == "timeout",
						if mode == "exit" then 9 else 0,
						"quota error"
					)
				end,
			} { system = "judge", parts = {} }
			if mode == "invalid" then
				expect(J.parseVerdict(assert(reply.text), J.DEFAULT_RUBRIC, P)):toBe(nil)
			else
				expect({ reply.text == nil, reply.error ~= nil }):toEqual { true, true }
				if mode == "exit" then
					expect(assert(reply.error)):toContain "quota error"
				end
			end
		end)
	end

	it("runs Agy blind judge in neutral directories with structured output and parallel orders", function()
		local mem, seen: { E.Command }, firsts: { string }, q: { () -> () } = neutralFiles(), {}, {}, {}
		local tr = J.agyCli {
			files = mem.files,
			directory = "/neutral-agy",
			encode = enc,
			decode = P,
			model = "gemini-4-neon-medium",
			effort = "medium",
			command = { "agy-fixture" },
			deadlineSeconds = 45,
			execute = function(cmd: E.Command): E.Execution
				seen[#seen + 1] = cmd
				local dir = assert(cmd.cwd)
				firsts[#firsts + 1] = mem.files.read(dir .. "/image-01.png")
				expect(mem.files.read(dir .. "/prompt.md")):toContain "./image-02.png"
				local schema = W.record(P(mem.files.read(dir .. "/schema.json")))
				expect(W.record(W.record(schema.properties).criteria).required):toEqual { "fit" }
				local so = { criteria = { fit = "tie" }, overall = "tie", confidence = 0.9, reasons = { "matched" } }
				local lines = {
					'{"event":"init","conversation_id":"c1","init":{"model":"gemini-4-neon-medium"}}',
					agyTool("read_file", { Path = dir .. "/image-01.png" }),
					enc {
						event = "result",
						result = { status = "SUCCESS", response = "concatenated", structured_output = so },
					},
				}
				return F.exec(table.concat(lines, "\n") .. "\n")
			end,
		}
		local res = J.compare(AUTH, {
			transport = tr,
			decode = P,
			seed = 2,
			attempts = 1,
			rubric = FIT,
			spawn = function(fn: () -> ())
				q[#q + 1] = fn
			end,
			wait = function()
				local job = table.remove(q, 1)
				if job ~= nil then
					job()
				end
			end,
		})
		expect({ res.status, res.consistent, #seen, firsts[1] ~= firsts[2] }):toEqual { "judged", true, 2, true }
		for _, cmd in seen do
			local a = cmd.argv
			expect({ a[1], flag(a, "--model"), flag(a, "--effort"), flag(a, "--json-schema"), cmd.deadlineSeconds }):toEqual {
				"agy-fixture",
				"gemini-4-neon-medium",
				"medium",
				"./schema.json",
				45,
			}
			expect(table.find(a, "--disable-slash-commands") ~= nil):toBe(true)
		end
	end)

	local agyModes: { { string } } = {
		{ "not-started" },
		{ "timeout" },
		{ "exit", "auth error" },
		{ "disallowed-tool", "disallowed tools" },
		{ "outside-read", "outside its neutral directory" },
		{ "incomplete" },
		{ "missing" },
	}
	for _, row in agyModes do
		local mode, want = row[1], row[2]
		it("rejects Agy judge " .. mode, function()
			local mem = F.memory()
			local reply = J.agyCli {
				files = mem.files,
				directory = "/neutral-agy-bad",
				encode = enc,
				decode = P,
				execute = function(cmd: E.Command): E.Execution
					local okRes = enc { event = "result", result = { status = "SUCCESS", response = verdict "tie" } }
						.. "\n"
					local out = if mode == "disallowed-tool"
						then agyTool("run_command", { CommandLine = "ls" }) .. "\n" .. okRes
						elseif mode == "outside-read" then agyTool(
							"read_file",
							{ Path = assert(cmd.cwd) .. "/../secret.png" }
						) .. "\n" .. okRes
						elseif mode == "incomplete" then '{"event":"init","conversation_id":"c1","init":{}}\n'
						elseif mode == "missing" then '{"event":"result","result":{"status":"SUCCESS","response":""}}\n'
						else okRes
					return F.exec(
						out,
						mode ~= "not-started",
						mode == "timeout",
						if mode == "exit" then 7 else 0,
						"auth error"
					)
				end,
			} { system = "judge", parts = {} }
			expect({ reply.text == nil, reply.error ~= nil }):toEqual { true, true }
			if want ~= nil then
				expect(assert(reply.error)):toContain(want)
			end
		end)
	end

	it("measures agreement with human labels as percent and Cohen's kappa", function()
		local humans = { "a", "a", "a", "a", "b", "b", "b", "tie", "tie", "a" }
		local judges = { "a", "a", "a", "b", "b", "b", "a", "tie", "a", "a" }
		local js: { E.Judgment }, ls: { E.Label } = {}, {}
		for i = 1, #humans do
			js[i] = {
				id = "c" .. i,
				task = "t",
				agent = "g",
				seed = 1,
				device = "d",
				a = "a",
				b = "b",
				status = "judged",
				order = "a-first",
				presentations = {},
				scoreA = 0.5,
				criteria = {},
				winner = judges[i],
				consistent = true,
			}
			ls[i] = { comparison = "c" .. i, winner = humans[i] }
		end
		ls[#ls + 1] = { comparison = "missing", winner = "a" }
		local cal = J.calibrate(js, J.decodeLabels(P(enc { schemaVersion = 1, labels = ls })))
		expect({ cal.compared, cal.unjudged, cal.confusion.a.b }):toEqual { 10, { "missing" }, 1 }
		expect(cal.categories):toEqual { "a", "b", "tie" }
		expect(cal.agreement):toBeCloseTo(0.7)
		expect(cal.kappa):toBeCloseTo(0.29 / 0.59)
		local dup = P(
			enc { schemaVersion = 1, labels = { { comparison = "x", winner = "a" }, { comparison = "x", winner = "b" } } }
		)
		throws("repeats", J.decodeLabels, dup)
	end)

	it("a suite rubric replaces the default criteria and adds its instructions", function()
		expect(J.decodeRubric(nil, "suite.judge.rubric")):toBeNil()
		local spec = {
			instructions = "Prefer the interface that keeps the world in view.",
			criteria = {
				{ id = "attention", description = "The next decision stands out." },
				{ id = "identity", description = "The interface belongs to this game." },
			},
		}
		local rubric = assert(J.decodeRubric(P(enc(spec)), "suite.judge.rubric"))
		expect({ #rubric.criteria, rubric.criteria[2].id }):toEqual { 2, "identity" }
		local seen: { E.JudgeRequest } = {}
		local ans = enc {
			criteria = { attention = "first", identity = "first" },
			overall = "first",
			confidence = 0.7,
			reasons = { "clearer next action" },
		}
		local j = J.compare(PAIR, {
			transport = function(req)
				seen[#seen + 1] = req
				return { text = ans }
			end,
			decode = P,
			seed = 3,
			rubric = rubric,
		})
		expect({ j.status, seen[1].system:find("keeps the world in view", 1, true) ~= nil, j.criteria.identity ~= nil }):toEqual {
			"judged",
			true,
			true,
		}
		expect(seen[1].criteria):toEqual { "attention", "identity" }
		local bads: { { unknown } } = {
			{ '{"criteria":[]}', "at least one criterion" },
			{ '{"criteria":[{"id":"a","description":"x"},{"id":"a","description":"y"}]}', "repeats" },
			{ '{"criteria":[{"id":"a","description":"x","weight":2}]}', "weight" },
		}
		for _, b in bads do
			throws(tostring(b[2]), J.decodeRubric, P(tostring(b[1])), "suite.judge.rubric")
		end
	end)
end)

return nil
