--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect, throws = Test.describe, Test.it, Test.expect, Brief.throws

local E = require "../src/agent-eval"
local L = require "../src/lute"
local has = require("./lib/record").has

local Ledger = E.ledger
local readReport = Ledger.reportReader "AB%-%d%d"

type Ruled = { id: string, verdict: string, findings: { { verdict: string, detail: string } }? }
type Opts = { rows: { E.LedgerRow }?, problems: { string }?, extra: E.LedgerDocument?, passes: number?, since: string? }
type Draft = {
	run: string,
	day: number,
	rows: { Ruled },
	report: string?,
	judge: string?,
	family: string?,
	builder: string?,
	mark: string?,
	sha: string?,
}

local PASS: { Ruled } = { { id = "AB-01", verdict = "PASS" } }
local REBUILD: { Ruled } = { { id = "AB-01", verdict = "REBUILD" } }

local function mdOf(d: Draft): string
	if d.report ~= nil then
		return d.report
	end
	local lines = { "# " .. d.run }
	for _, r in d.rows do
		lines[#lines + 1] = ("| %s | %s |"):format(r.id, r.verdict)
	end
	return table.concat(lines, "\n")
end

local function recOf(d: Draft, text: string): { [string]: unknown }
	local rows = {}
	for i, r in d.rows do
		rows[i] = { id = r.id, verdict = r.verdict, views = { "wide", "tall" }, findings = r.findings }
	end
	return {
		run = d.run,
		judgedAt = ("2026-01-%02dT10:00:00Z"):format(d.day),
		commit = string.rep("a", 40),
		builder = { family = "north", session = d.builder or "build-1" },
		judge = { family = d.family or "south", session = d.judge or "judge-" .. d.run },
		report = d.run .. ".md",
		reportSha256 = d.sha or L.sha256(text),
		captures = { { directory = "captures/" .. d.run, view = "wide" } },
		rows = rows,
	}
end

local function compile(drafts: { Draft }, options: Opts?): E.LedgerResult
	local cfg: Opts = options or {}
	local recs: { E.LedgerDocument }, reps: { E.LedgerDocument }, marks: { [string]: string } = {}, {}, {}
	for i, d in drafts do
		local text = mdOf(d)
		reps[i], marks[d.run] = { path = d.run .. ".md", text = text }, d.mark or d.run
		recs[i] = { path = d.run .. ".json", text = L.encode(recOf(d, text)) }
	end
	if cfg.extra ~= nil then
		reps[#reps + 1] = cfg.extra
	end
	return Ledger.compile {
		rows = cfg.rows or { { id = "AB-01", views = { "wide", "tall" }, claimed = false } },
		records = recs,
		reports = reps,
		now = "2026-02-01T00:00:00Z",
		since = cfg.since,
		passes = cfg.passes,
		judges = { "south", "north" },
		decode = L.parse,
		hash = L.sha256,
		readReport = readReport,
		verify = function(rec): E.LedgerEvidence
			return { views = { wide = true, tall = true }, marks = { marks[rec.run] }, problems = cfg.problems or {} }
		end,
	}
end

describe("ledger compiler", function()
	it("clears a row after two independent passes and promotes it", function()
		local one = compile { { run = "r1", day = 1, rows = PASS } }
		local two = compile { { run = "r2", day = 2, rows = PASS }, { run = "r1", day = 1, rows = PASS } }
		expect({ one.standings[1].state, one.cleared }):toEqual { "partial", 0 }
		has(two, { problems = {}, promoted = { "AB-01" }, complete = true })
		has(two.standings[1], { state = "cleared", runs = { "r1", "r2" } })
		expect(compile({ { run = "r1", day = 1, rows = PASS } }, { passes = 1 }).complete):toBe(true)
	end)

	it("starts the count again after a rebuild and reopens a claimed row", function()
		local r1: Draft, r2: Draft, r3: Draft =
			{ run = "r1", day = 1, rows = PASS },
			{ run = "r2", day = 2, rows = PASS },
			{ run = "r3", day = 3, rows = REBUILD }
		local broken = compile({ r1, r2, r3 }, { rows = { { id = "AB-01", views = { "wide" }, claimed = true } } })
		local mended = compile { r1, { run = "r2", day = 2, rows = REBUILD }, { run = "r3", day = 3, rows = PASS } }
		expect({ broken.standings[1].state, mended.standings[1].state }):toEqual { "rebuild", "partial" }
		expect(broken.reopened):toEqual { "AB-01" }
	end)

	it("does not count reused judges, reports or captures as independent", function()
		local cases: { { d: Draft, want: string } } = {
			{ d = { run = "r2", day = 2, rows = PASS, judge = "judge-a" }, want = "reuses the judge session" },
			{ d = { run = "r2", day = 2, rows = PASS, mark = "r1" }, want = "reuses a capture" },
			{ d = { run = "r2", day = 1, rows = PASS }, want = "shares its time" },
			{ d = { run = "r2", day = 2, rows = PASS, builder = "judge-a" }, want = "built a shot" },
		}
		for _, c in cases do
			local st = compile({ { run = "r1", day = 1, rows = PASS, judge = "judge-a" }, c.d }).standings[1]
			expect(st.state .. ": " .. st.detail):toContain(c.want)
		end
	end)

	it("refuses records that audit badly", function()
		local cases: { { d: Draft, want: string } } = {
			{ d = { run = "r1", day = 1, rows = PASS, family = "north" }, want = "own family" },
			{ d = { run = "r1", day = 1, rows = PASS, family = "west" }, want = "unlisted judge family west" },
			{ d = { run = "r1", day = 1, rows = PASS, judge = "build-1" }, want = "built the shot" },
			{ d = { run = "r1", day = 1, rows = PASS, sha = string.rep("0", 64) }, want = "changed after" },
		}
		for _, c in cases do
			local res = compile { c.d }
			expect(res.standings[1].state):toBe "unproved"
			expect(table.concat(res.problems, "\n")):toContain(c.want)
		end
		local flat = compile({ { run = "r1", day = 1, rows = PASS } }, { problems = { "frame is flat" } })
		expect(flat.problems):toEqual { "r1: frame is flat" }
	end)

	it("holds a record to what its report says", function()
		local cases: { { md: string, rows: { Ruled }, st: string } } = {
			{ md = "| AB-01 | PASS with notes |", rows = PASS, st = "unproved" },
			{ md = "nothing", rows = PASS, st = "unproved" },
			{ md = "AB-01 must be a REBUILD", rows = PASS, st = "rebuild" },
			{ md = "| AB-01 | REBUILD |", rows = {}, st = "rebuild" },
		}
		for _, c in cases do
			expect(compile({ { run = "r1", day = 1, rows = c.rows, report = c.md } }).standings[1].state):toBe(c.st)
		end
		local parsed = readReport "| AB-01 and AB-02 | **PASS.** clean |\n| AB-03 | BLOCKED |"
		expect(parsed):toEqual { ["AB-01"] = "pass", ["AB-02"] = "pass", ["AB-03"] = "unproved" }
		local find = { { verdict = "FAIL", detail = "it floats" } }
		local down = compile { { run = "r1", day = 1, rows = { { id = "AB-01", verdict = "PASS", findings = find } } } }
		expect(down.standings[1].detail):toBe "r1 fail finding: it floats"
	end)

	it("reports unclaimed reports, unknown rows, unreadable records and unseen views", function()
		local two: { Ruled } = { { id = "AB-01", verdict = "PASS" }, { id = "AB-77", verdict = "PASS" } }
		local res = compile(
			{ { run = "r1", day = 1, rows = two } },
			{ extra = { path = "stray.md", text = "| AB-01 | FAIL |" } }
		)
		expect(res.standings[1].state):toBe "rebuild"
		expect(res.problems):toEqual {
			"r1: rules on AB-77, which is not in the ledger",
			"stray.md: no record claims this report",
		}
		local sq: { E.LedgerRow } = { { id = "AB-01", views = { "square" }, claimed = false } }
		local blk: { E.LedgerRow } =
			{ { id = "AB-01", views = { "wide" }, claimed = false, blocked = "still planned" } }
		local u = compile({ { run = "r1", day = 1, rows = PASS } }, { rows = sq }).standings[1]
		local b = compile({ { run = "r1", day = 1, rows = PASS } }, { rows = blk, passes = 1 }).standings[1]
		expect({ u.detail, b.state, b.detail }):toEqual { "r1 was not judged at square", "unproved", "still planned" }
		throws("record.judgedAt", Ledger.decodeRecord, { run = "r1" })
	end)

	it("leaves out records before the start time", function()
		local res = compile({ { run = "r1", day = 1, rows = PASS } }, { since = "2026-01-02T00:00:00Z" })
		expect({ res.standings[1].state, res.problems }):toEqual { "unjudged", {} }
	end)

	it("writes a dashboard and a patch that git accepts in shape", function()
		local text = Ledger.dashboard(
			"Rows",
			compile { { run = "r1", day = 1, rows = PASS } },
			function(id: string): string
				return id:sub(1, 2)
			end
		)
		expect(text):toContain "**0/1 cleared.**"
		expect(text):toContain "| AB | 0 | 1 | 0 | 0 | 0 |"
		expect(Ledger.restate("| AB-01 | opens \\| closes | open |", "pass: r1")):toBe "| AB-01 | opens \\| closes | pass: r1 |"
		local d1 = "--- a/l.md\n+++ b/l.md\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n"
		local d2 =
			"--- a/l.md\n+++ b/l.md\n@@ -2,1 +2,1 @@\n-b\n\\ No newline at end of file\n+B\n\\ No newline at end of file\n"
		expect(Ledger.diff({ path = "l.md", text = "a\nb\nc\nd\n" }, { [2] = "B" }, 1)):toBe(d1)
		expect(Ledger.diff({ path = "l.md", text = "a\nb" }, { [2] = "B" }, 0)):toBe(d2)
		expect(Ledger.diff({ path = "l.md", text = "a\n" }, {})):toBe ""
	end)

	it("memoizes passing verification results by record identity and media digest", function()
		local stored: { [string]: E.LedgerEvidence }, digest: string?, calls, probs = {}, "sha-v1", 0, {}
		local verify = Ledger.cachedVerify(function(rec): E.LedgerEvidence
			calls += 1
			return { views = { wide = true, tall = true }, marks = { rec.run }, problems = probs }
		end, {
			store = {
				get = function(k: string): E.LedgerEvidence?
					return stored[k]
				end,
				set = function(k: string, v: E.LedgerEvidence)
					stored[k] = v
				end,
			},
			mediaDigest = function(): string?
				return digest
			end,
		})
		local rec =
			Ledger.decodeRecord(recOf({ run = "r1", day = 1, rows = PASS, judge = "judge-1" }, "| AB-01 | PASS |"))
		local first = verify(rec)
		expect({ calls, first.marks }):toEqual { 1, { "r1" } }
		first.marks[1] = "mutated"
		expect({ calls, verify(rec).marks }):toEqual { 1, { "r1" } }
		digest = "sha-v2"
		expect({ verify(rec).marks, calls }):toEqual { { "r1" }, 2 }
		digest = nil
		expect({ verify(rec).marks, calls }):toEqual { { "r1" }, 3 }
		digest, probs = "sha-fail", { "flat frame" }
		expect({ verify(rec).problems, verify(rec).problems, calls }):toEqual { { "flat frame" }, { "flat frame" }, 5 }
		for k, v in stored do
			v.problems = { "poisoned" }
			stored[k] = v
		end
		digest, probs = "sha-v1", {}
		expect({ verify(rec).problems, calls }):toEqual { {}, 6 }
	end)
end)

return nil
