--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect, throws = Test.describe, Test.it, Test.expect, Brief.throws

local E = require "../src/agent-eval"
local Result = require "../src/agent-eval/result"
local F = require "./agent-eval-fakes"
local L = require "../src/lute"

local P, enc = L.parse, F.json

local function savedResult(arm: string, img: string): E.RunResult
	local m: Result.Metrics = {
		turns = 0.001,
		messages = 0.001,
		subagentMessages = 0,
		inputTokens = 0.5,
		cacheCreationTokens = 0,
		cacheReadTokens = 0.25,
		outputTokens = 0.25,
		totalTokens = 1,
		costUsd = 0.00001,
		wallSeconds = 1,
		agentSeconds = 1,
		turnLatencies = {},
		turnIntervals = {},
		toolCalls = 0,
		toolErrors = 0,
		permissionDenials = 0,
	}
	return {
		schemaVersion = 1,
		id = ("t/%s/agent/1"):format(arm),
		digest = "d",
		suite = "suite",
		task = "t",
		tier = "core",
		arm = arm,
		agent = "agent",
		adapter = "replay",
		seed = 1,
		order = 1,
		status = "completed",
		passed = true,
		checksPassed = true,
		exceeded = {},
		metrics = m,
		session = { finish = "success", usageSource = "result", tools = {}, mcpServers = {}, malformed = 0 },
		checks = {},
		scores = {},
		audits = {},
		captures = { { device = "phone", label = "main", path = img, sha256 = arm, size = 14 } },
		timeToPassSeconds = 1,
		startedAt = 0,
		finishedAt = 0,
		directory = "/e",
	}
end

local function savedFixture()
	local mem = F.memory()
	local evalJson =
		'{"schemaVersion":1,"id":"suite","tasks":["tasks/t"],"arms":[{"id":"treatment"},{"id":"baseline"}],"agents":[{"id":"agent","adapter":"replay"}],"devices":[{"id":"phone","width":800,"height":400,"input":["touch"]}]}'
	mem.put("/s/eval.json", evalJson)
	mem.put("/s/tasks/t/task.json", '{"schemaVersion":1,"id":"t","title":"T","brief":"brief.md","starter":"starter"}')
	mem.put("/s/tasks/t/brief.md", "Make a shop.")
	mem.put("/s/tasks/t/starter/a.txt", "a")
	local entries: { { path: string } }, results: { E.RunResult } = {}, {}
	for i, arm in { "treatment", "baseline" } do
		local img = "/e/" .. arm .. "/main.png"
		local saved = savedResult(arm, img)
		mem.put(img, F.PNG)
		mem.put("/e/" .. arm .. "/result.json", enc(saved))
		results[i], entries[i] = saved, { path = arm }
	end
	mem.put("/e/index.json", enc { runs = entries })
	return mem.files, E.decodeSuite(P(evalJson), "/s/eval.json", F.loader(mem.files)), results
end

describe("agent evaluation statistics", function()
	it("computes nearest-rank percentiles and medians", function()
		local s, v = E.stats, { 5, 1, 4, 2, 3, 6, 7, 8, 9, 10 }
		expect({ s.percentile(v, 50), s.percentile(v, 95), s.percentile({}, 50) == nil, v[1] }):toEqual { 5, 10, true, 5 }
		expect({ s.median(v), s.median { 3, 1, 2 }, s.mean { 1, 2, 3 } }):toEqual { 5.5, 2, 2 }
	end)

	it("draws a seeded paired bootstrap interval", function()
		local units: { number }, s = {}, E.stats
		for i = 1, 40 do
			units[i] = i % 2
		end
		local a = s.bootstrap { units = units, statistic = s.mean, resamples = 500, seed = 5 }
		local b = s.bootstrap { units = units, statistic = s.mean, resamples = 500, seed = 5 }
		local other = s.bootstrap { units = units, statistic = s.mean, resamples = 500, seed = 6 }
		local c = s.bootstrap { units = { 2, 2, 2 }, statistic = s.mean, resamples = 50, seed = 1 }
		local lo, hi = assert(a.lower), assert(a.upper)
		expect(a):toEqual(b)
		expect({ a.estimate, a.valid }):toEqual { 0.5, 500 }
		expect({ lo < 0.5 and hi > 0.5, lo > 0.25 and hi < 0.75 }):toEqual { true, true }
		local none: { number } = {}
		local emptyNil = s.bootstrap({ units = none, statistic = s.mean, seed = 1 }).estimate == nil
		expect({ other.lower == lo and other.upper == hi, c.lower, c.upper, emptyNil }):toEqual { false, 2, 2, true }
	end)
end)

describe("saved agent judgments", function()
	it("loads saved runs and refuses missing indexes and malformed results", function()
		local files, _, results = savedFixture()
		expect(E.load("/e", files, P)):toEqual(results)
		throws("no run index", E.load, "/missing", files, P)
		files.write("/e/treatment/result.json", "{}")
		expect(function()
			E.load("/e", files, P)
		end):toThrow()
	end)

	it("judges captured screenshots once and reuses unchanged judgments", function()
		local files, decoded, results = savedFixture()
		local left, cmps = results[1], E.judge.comparisons(decoded, results)
		expect(#cmps):toBe(1)
		expect({ cmps[1].id, cmps[1].brief }):toEqual { "t/agent/seed-1/phone/treatment~baseline", "Make a shop." }
		expect(cmps[1].deviceText):toBe "phone, 800x400 pixels at scale 1, touch"
		local calls = 0
		local opts: E.JudgeOptions = {
			suite = decoded,
			results = results,
			transport = function(req)
				calls += 1
				local first = ""
				for _, part in req.parts do
					if part.image ~= nil then
						first = part.image
						break
					end
				end
				local choice = if first == left.captures[1].path then "first" else "second"
				return { text = F.verdict(choice), model = "judge" }
			end,
			transportName = "fake",
			files = files,
			hash = F.hash,
			encode = L.encode,
			decode = P,
			evidence = "/e",
			seed = 9,
		}
		local first, again = E.judge.run(opts), E.judge.run(opts)
		expect({ calls, first[1].winner, first[1].consistent }):toEqual { 2, "treatment", true }
		expect({ again[1].winner, #again[1].presentations }):toEqual { "treatment", 2 }
		for _, row in { { "codex:model-a:medium", 4 }, { "codex:model-b:high", 6 }, { "fake", 6 } } do
			opts.transportName = tostring(row[1])
			E.judge.run(opts)
			expect(calls):toBe(row[2])
		end
		expect(#files.list "/e/judgments"):toBe(3)
		left.captures[1].sha256 = "changed"
		E.judge.run(opts)
		local loaded = E.judge.load("/e", files, P)
		expect({ calls, #loaded, loaded[1].scoreA, loaded[1].presentations[1].verdict ~= nil }):toEqual { 8, 1, 1, true }
	end)
end)

return nil
