--!strict

local Cli = require "../src/lute/gate-cli"
local Gate = require "../src/gate"
local Test = require "./harness"
local F = require "./lib/gate-fixture"
local it, expect, eq = Test.it, Test.expect, F.eq

local function p(id: string, tier: string, after: { string }?): Gate.ProducerDraft
	return F.cmd(id, { argv = { id }, tier = tier, after = after })
end
local function ts(id: string, locs: { string }, after: { string }?, tier: string?): Gate.ProducerDraft
	return { id = id, kind = "tests", argv = { id }, tier = tier, locators = locs, after = after }
end
local function draft(): Gate.Draft
	local sp = ts("specs", { "tests/a.verify.luau", "tests/b.verify.luau", "tests/c.verify.luau" }, nil, "fast")
	return { id = "sharded", producers = { p("types", "full"), p("format", "fast"), p("release", "release"), sp } }
end
local weights: Cli.Weights = {
	producers = { types = 90, format = 10 },
	files = { ["tests/a.verify.luau"] = 100, ["tests/b.verify.luau"] = 40, ["tests/c.verify.luau"] = 30 },
}
local function sh(d: Gate.Draft, i: number, n: number, w: Cli.Weights, t: { string }): Cli.Share
	return Cli.shard(d, { index = i, count = n }, w, t)
end

it("parses a shard and its weight files", function()
	local c = assert(Cli.parse { "--shard", "2/3", "--weights", "w.json", "--record-weights", "r.json" })
	local s = assert(c.shard)
	eq({ s.index, s.count, c.weights, c.recordWeights }, { 2, 3, "w.json", "r.json" })
	for _, b in { "0/3", "4/3", "1/0", "two/3" } do
		local ref, prob = Cli.parse { "--shard", b }
		assert(ref == nil and prob ~= nil)
	end
end)
it("assigns every selected producer and spec file to exactly one shard", function()
	local seen: { [string]: number } = {}
	for i = 1, 3 do
		local s = sh(draft(), i, 3, weights, { "fast", "full" })
		for _, id in s.only do
			seen[id] = (seen[id] or 0) + 1
		end
		for _, f in s.files do
			seen[f] = (seen[f] or 0) + 1
		end
	end
	for _, n in { "types", "format", "tests/a.verify.luau", "tests/b.verify.luau", "tests/c.verify.luau" } do
		expect(`{n} {seen[n]}`):toBe(`{n} 1`)
	end
	assert(seen.release == nil and seen.specs == nil)
end)
it("balances measured weight across shards", function()
	local loads: { number } = {}
	for i = 1, 3 do
		loads[i] = sh(draft(), i, 3, weights, {}).load
	end
	table.sort(loads)
	assert(loads[3] == 100 and loads[1] >= 40)
end)
it("gives unmeasured work the median weight", function()
	local s = sh(draft(), 1, 1, { producers = {}, files = {} }, { "fast", "full" })
	eq({ #s.only, #s.files, s.load }, { 2, 3, 5 })
end)
it("records producer and spec file durations from an outcome", function()
	local m = Cli.measured({ producers = { kept = 3 }, files = {} }, {
		{ id = "types", timed = true, durationMicros = 12_340_000 },
		{ id = "flaky", timed = false, durationMicros = 99_000_000 },
		{ id = "specs", timed = false, durationMicros = 1 },
	}, {
		{ source = "tests/a.verify.luau", durationMicros = 1_000_000 },
		{ source = "tests/a.verify.luau", durationMicros = 2_000_000 },
		{ source = "command:types", durationMicros = 5 },
	})
	eq({ m.producers.types, m.producers.kept, m.files["tests/a.verify.luau"] }, { 12.3, 3, 3 })
	assert(m.producers.flaky == nil and m.producers.specs == nil and m.files["command:types"] == nil)
end)
it("keeps a producer with the producers it runs after", function()
	local ps = {
		p("perf", "full"),
		p("perf-memory", "full", { "perf" }),
		p("build", "full"),
		p("canary", "full", { "build" }),
	}
	local d: Gate.Draft = { id = "dependent", producers = ps }
	local w: Cli.Weights = { producers = { perf = 50, ["perf-memory"] = 1, build = 50, canary = 1 }, files = {} }
	for i = 1, 2 do
		local s = sh(d, i, 2, w, {})
		local has: { [string]: boolean } = {}
		for _, id in s.only do
			has[id] = true
		end
		assert(has.perf == has["perf-memory"] and has.build == has.canary and s.load == 51)
	end
end)
it("keeps spec files with the spec files of the producers they run after", function()
	local ps = {
		ts("check-a", { "check:a" }),
		ts("time-a", { "time:a" }, { "check-a" }),
		ts("check-b", { "check:b" }),
		ts("time-b", { "time:b" }, { "check-b" }),
		ts("loose", { "loose:1", "loose:2" }),
	}
	local d: Gate.Draft = { id = "linked", producers = ps }
	local fs = { ["check:a"] = 5, ["time:a"] = 40, ["check:b"] = 5, ["time:b"] = 30, ["loose:1"] = 1, ["loose:2"] = 1 }
	local w: Cli.Weights = { producers = {}, files = fs }
	local own: { [string]: number }, tot = {}, 0
	for i = 1, 2 do
		local s = sh(d, i, 2, w, {})
		for _, f in s.files do
			own[f] = i
		end
		tot += s.load
	end
	assert(tot == 82 and own["check:a"] == own["time:a"] and own["check:b"] == own["time:b"])
	assert(own["check:a"] ~= own["check:b"] and own["loose:1"] ~= nil and own["loose:2"] ~= nil)
end)
it("keeps a build and all dependent test files on the same shard", function()
	local d = draft()
	d.producers[4].after = { "types" }
	for i = 1, 3 do
		local s = sh(d, i, 3, weights, {})
		expect(#s.files):toBe(if table.find(s.only, "types") then 3 else 0)
	end
end)

return nil
