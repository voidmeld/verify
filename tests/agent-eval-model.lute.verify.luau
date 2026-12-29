--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local E = require "../src/agent-eval"
local F = require "./agent-eval-fakes"
local P = require("../src/lute").parse
local W = require "../src/lute/wire"

type Obj = { [string]: unknown }

local function base(tasks: { string }?): Obj
	local arms = { { id = "left" }, { id = "right" } }
	local agents = { { id = "agent", adapter = "claude-code", model = "m" } }
	return {
		schemaVersion = 1,
		id = "suite",
		tasks = tasks or { "tasks/a" },
		arms = arms,
		agents = agents,
		seeds = { 1, 2 },
	}
end

local function task(patch: Obj?, drop: string?): Obj
	local v: Obj = {
		schemaVersion = 1,
		id = "a",
		title = "A",
		brief = "brief.md",
		starter = "starter",
		checks = { { id = "c", kind = "command", argv = { "true" } } },
	}
	for k, item in patch or {} do
		v[k] = item
	end
	if drop ~= nil then
		v[drop] = nil
	end
	return v
end

local function setup(suiteVal: Obj, tasks: { [string]: Obj }): (F.Memory, E.Loader)
	local mem = F.memory()
	mem.put("/s/eval.json", F.json(suiteVal))
	for name, v in tasks do
		mem.put(("/s/tasks/%s/task.json"):format(name), F.json(v))
		mem.put(("/s/tasks/%s/brief.md"):format(name), "brief " .. name)
		mem.put(("/s/tasks/%s/starter/file.txt"):format(name), "x")
	end
	return mem, F.loader(mem.files)
end

local function load(suiteVal: Obj, tasks: { [string]: Obj }): (E.Suite?, string?)
	local mem, loader = setup(suiteVal, tasks)
	local ok, res = pcall(E.decodeSuite, P(mem.files.read "/s/eval.json"), "/s/eval.json", loader)
	return if ok then res else nil, if ok then nil else tostring(res)
end

local function refusal(suiteVal: Obj, tasks: { [string]: Obj }): string
	local suite, err = load(suiteVal, tasks)
	assert(suite == nil, "the definition was accepted")
	return assert(err)
end

describe("agent evaluation task model", function()
	it("decodes a suite with defaults and resolved paths", function()
		local v = base()
		v.budgets = { maxTurns = 30, wallSeconds = 900 }
		v.devices = { { id = "phone", width = 844, height = 390, scale = 3, input = { "touch" } } }
		local d = assert(load(v, { a = task { budgets = { maxTurns = 5 } } }))
		local f = d.tasks[1]
		expect({ d.id, d.directory, #d.tasks, f.brief, f.briefText, f.starter }):toEqual {
			"suite",
			"/s",
			1,
			"/s/tasks/a/brief.md",
			"brief a",
			"/s/tasks/a/starter",
		}
		expect({
			f.tier,
			f.budgets.maxTurns,
			f.budgets.wallSeconds,
			f.devices[1].scale,
			f.checks[1].required,
			d.parallelism,
		}):toEqual { "default", 5, 900, 3, true, 1 }
	end)

	it("refuses malformed tasks with a named field", function()
		local cases: { { string } } = {
			{ '{"from":"a"}', "exactly one of starter or from" },
			{ '{"arms":{"middle":{}}}', "undeclared arm" },
			{ '{"extra":true}', 'unknown field "extra"' },
			{ '{"checks":[{"id":"v","kind":"verify","argv":["x"]}]}', "must pass {report}" },
			{ '{"checks":[{"id":"u","kind":"audit"}]}', "is required for an audit check" },
			{
				'{"checks":[{"id":"one","kind":"command","argv":["x"],"after":["two"]},{"id":"two","kind":"command","argv":["x"]}]}',
				"not an earlier check",
			},
			{ '{"checks":[{"id":"d","kind":"command","argv":["x"],"perDevice":true}]}', "no devices" },
			{ '{"id":"bad id"}', "identifier" },
		}
		for _, c in cases do
			expect(refusal(base(), { a = task(W.record(P(c[1]))) })):toContain(c[2])
		end
	end)

	it("orders follow-ups after their source and refuses cycles", function()
		local d =
			assert(load(base { "tasks/b", "tasks/a" }, { a = task(), b = task({ id = "b", from = "a" }, "starter") }))
		expect({ d.tasks[1].id, d.tasks[2].id }):toEqual { "a", "b" }
		local cyc = { a = task({ from = "b" }, "starter"), b = task({ id = "b", from = "a" }, "starter") }
		expect(refusal(base { "tasks/a", "tasks/b" }, cyc)):toContain "follow-up cycle"
		expect(refusal(base(), { a = task({ from = "z" }, "starter") })):toContain "unknown task"
	end)

	it("plans deterministic runs that rotate the arm order by seed", function()
		local mem, loader =
			setup(base { "tasks/a", "tasks/b" }, { a = task(), b = task({ id = "b", from = "a" }, "starter") })
		local decoded = E.decodeSuite(P(mem.files.read "/s/eval.json"), "/s/eval.json", loader)
		local specs, ids: { string } = E.plan(decoded, loader), {}
		for i, s in specs do
			ids[i] = s.id
		end
		local want = {
			"a/left/agent/1",
			"a/right/agent/1",
			"b/left/agent/1",
			"b/right/agent/1",
			"a/right/agent/2",
			"a/left/agent/2",
			"b/right/agent/2",
			"b/left/agent/2",
		}
		expect(ids):toEqual(want)
		local again, narrowed = E.plan(decoded, loader), E.plan(decoded, loader, { tasks = { "b" }, seeds = { 2 } })
		expect({ specs[3].parent, specs[1].path, again[5].digest }):toEqual {
			"a/left/agent/1",
			"runs/a/left/agent/seed-1",
			specs[5].digest,
		}
		expect({ specs[1].digest == specs[2].digest, #narrowed, narrowed[1].parent }):toEqual {
			false,
			2,
			"a/right/agent/2",
		}
		mem.files.write("/s/tasks/a/starter/file.txt", "y")
		local rerun = E.plan(E.decodeSuite(P(mem.files.read "/s/eval.json"), "/s/eval.json", loader), loader)
		expect({ rerun[1].digest == specs[1].digest, rerun[3].digest == specs[3].digest }):toEqual { false, false }
	end)
end)

describe("agent evaluation transcripts", function()
	it("parses a Claude Code stream with repeated message blocks, tools and a result", function()
		local t = E.transcript.parseClaudeStream(F.stream { session = "s", turns = 3, output = 50, cost = 0.25 }, P)
		expect({ t.status, t.subtype, t.turns, t.messages, t.usageSource, t.costUsd }):toEqual {
			"success",
			"success",
			3,
			3,
			"result",
			0.25,
		}
		expect({ t.toolCalls, t.startupSeconds, t.model, t.version, t.apiSeconds, t.result }):toEqual {
			3,
			0.5,
			"claude-opus-5-5",
			"9.9.9",
			4.5,
			"done",
		}
		expect(t.usage):toEqual { input = 30, cacheCreation = 300, cacheRead = 3000, output = 150 }
		expect({ t.toolNames, t.turnLatencies, t.turnIntervals }):toEqual { { Write = 3 }, { 2, 2, 2 }, { 2, 3, 3 } }
		expect(t.mcpServers):toEqual { { name = "docs", status = "connected" } }
		expect(t.toolSeconds):toBeCloseTo(2.7)
	end)

	it("sums message usage without a result, counts subagents apart and keeps malformed lines", function()
		local lines = F.stream { session = "s", turns = 2, output = 40, result = false }
		lines[#lines + 1] = F.line(9, "not json")
		lines[#lines + 1] = F.line(
			9.5,
			'{"type":"assistant","parent_tool_use_id":"outer","message":{"id":"sub-1","content":[{"type":"tool_use","id":"inner","name":"Read","input":{}}],"usage":{"input_tokens":1,"output_tokens":7}}}'
		)
		local t = E.transcript.parseClaudeStream(lines, P)
		expect({ t.status, t.usageSource, t.messages, t.subagentMessages, t.turns, t.malformed, t.toolCalls }):toEqual {
			"incomplete",
			"messages",
			2,
			1,
			2,
			1,
			3,
		}
		expect(t.usage):toEqual { input = 21, cacheCreation = 200, cacheRead = 2000, output = 87 }
	end)

	it("prefers per-model usage and drops latencies when a line has no time", function()
		local lines = F.stream { session = "s", turns = 1, output = 10 }
		local res = W.record(P(lines[#lines].text))
		res.modelUsage =
			P '{"claude-opus-5-5":{"inputTokens":5,"outputTokens":6,"cacheReadInputTokens":7,"cacheCreationInputTokens":8},"claude-haiku-5-5":{"inputTokens":1,"outputTokens":2,"cacheReadInputTokens":0,"cacheCreationInputTokens":0}}'
		lines[#lines] = F.line(nil, res)
		local t = E.transcript.parseClaudeStream(lines, P)
		expect({ t.usageSource, t.modelUsage["claude-haiku-5-5"].output, t.turnLatencies, t.toolSeconds == nil }):toEqual {
			"models",
			2,
			{},
			true,
		}
		expect(t.usage):toEqual { input = 6, cacheCreation = 8, cacheRead = 7, output = 8 }
	end)

	it("reads stamped and plain output lines", function()
		local got = E.adapters.parseStamped '1.250000\t{"a":1}\r\nplain line\n2.5\t{}\n'
		expect(got):toEqual { { at = 1.25, text = '{"a":1}' }, { text = "plain line" }, { at = 2.5, text = "{}" } }
	end)
end)

return nil
