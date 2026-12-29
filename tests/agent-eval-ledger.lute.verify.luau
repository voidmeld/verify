--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local AgentEval = require "../src/agent-eval"
local Lute = require "../src/lute"

local Ledger = AgentEval.ledger
local readReport = Ledger.reportReader "AB%-%d%d"

type Ruled = { id: string, verdict: string, findings: { { verdict: string, detail: string } }? }
type Options = {
	rows: { AgentEval.LedgerRow }?,
	problems: { string }?,
	extra: AgentEval.LedgerDocument?,
	passes: number?,
	since: string?,
}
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

local function reportOf(draft: Draft): string
	if draft.report ~= nil then
		return draft.report
	end
	local lines = { "# " .. draft.run }
	for _, row in draft.rows do
		lines[#lines + 1] = ("| %s | %s |"):format(row.id, row.verdict)
	end
	return table.concat(lines, "\n")
end

local function compile(drafts: { Draft }, options: Options?): AgentEval.LedgerResult
	local settings: Options = options or {}
	local records: { AgentEval.LedgerDocument }, reports: { AgentEval.LedgerDocument } = {}, {}
	local marks: { [string]: string } = {}
	for index, draft in drafts do
		local text = reportOf(draft)
		reports[index] = { path = draft.run .. ".md", text = text }
		marks[draft.run] = draft.mark or draft.run
		local rows = {}
		for at, row in draft.rows do
			rows[at] = { id = row.id, verdict = row.verdict, views = { "wide", "tall" }, findings = row.findings }
		end
		records[index] = {
			path = draft.run .. ".json",
			text = Lute.encode {
				run = draft.run,
				judgedAt = ("2026-01-%02dT10:00:00Z"):format(draft.day),
				commit = string.rep("a", 40),
				builder = { family = "north", session = draft.builder or "build-1" },
				judge = { family = draft.family or "south", session = draft.judge or "judge-" .. draft.run },
				report = draft.run .. ".md",
				reportSha256 = draft.sha or Lute.sha256(text),
				captures = { { directory = "captures/" .. draft.run, view = "wide" } },
				rows = rows,
			},
		}
	end
	if settings.extra ~= nil then
		table.insert(reports, settings.extra)
	end
	return Ledger.compile {
		rows = settings.rows or { { id = "AB-01", views = { "wide", "tall" }, claimed = false } },
		records = records,
		reports = reports,
		now = "2026-02-01T00:00:00Z",
		since = settings.since,
		passes = settings.passes,
		judges = { "south", "north" },
		decode = Lute.parse,
		hash = Lute.sha256,
		readReport = readReport,
		verify = function(record): AgentEval.LedgerEvidence
			return {
				views = { wide = true, tall = true },
				marks = { marks[record.run] },
				problems = settings.problems or {},
			}
		end,
	}
end

local PASS: { Ruled } = { { id = "AB-01", verdict = "PASS" } }
local REBUILD: { Ruled } = { { id = "AB-01", verdict = "REBUILD" } }

describe("ledger compiler", function()
	it("clears a row after two independent passes and promotes it", function()
		local one = compile { { run = "r1", day = 1, rows = PASS } }
		expect({ one.standings[1].state, one.cleared }):toEqual { "partial", 0 }
		local two = compile { { run = "r2", day = 2, rows = PASS }, { run = "r1", day = 1, rows = PASS } }
		expect(two.problems):toEqual {}
		expect(two.standings[1].state):toBe "cleared"
		expect(two.standings[1].runs):toEqual { "r1", "r2" }
		expect({ two.promoted, two.complete }):toEqual { { "AB-01" }, true }
		expect(compile({ { run = "r1", day = 1, rows = PASS } }, { passes = 1 }).complete):toBe(true)
	end)

	it("starts the count again after a rebuild and reopens a claimed row", function()
		local rows: { AgentEval.LedgerRow } = { { id = "AB-01", views = { "wide" }, claimed = true } }
		local broken = compile({
			{ run = "r1", day = 1, rows = PASS },
			{ run = "r2", day = 2, rows = PASS },
			{ run = "r3", day = 3, rows = REBUILD },
		}, { rows = rows })
		expect({ broken.standings[1].state, broken.reopened }):toEqual { "rebuild", { "AB-01" } }
		local mended = compile {
			{ run = "r1", day = 1, rows = PASS },
			{ run = "r2", day = 2, rows = REBUILD },
			{ run = "r3", day = 3, rows = PASS },
		}
		expect(mended.standings[1].state):toBe "partial"
	end)

	it("does not count reused judges, reports or captures as independent", function()
		local function state(second: Draft): string
			local result = compile { { run = "r1", day = 1, rows = PASS, judge = "judge-a" }, second }
			return result.standings[1].state .. ": " .. result.standings[1].detail
		end
		expect(state { run = "r2", day = 2, rows = PASS, judge = "judge-a" }):toContain "reuses the judge session"
		expect(state { run = "r2", day = 2, rows = PASS, mark = "r1" }):toContain "reuses a capture"
		expect(state { run = "r2", day = 1, rows = PASS }):toContain "shares its time"
		expect(state { run = "r2", day = 2, rows = PASS, builder = "judge-a" }):toContain "built a shot"
	end)

	it("refuses records that audit badly", function()
		local function problem(draft: Draft): string
			local result = compile { draft }
			expect(result.standings[1].state):toBe "unproved"
			return table.concat(result.problems, "\n")
		end
		expect(problem { run = "r1", day = 1, rows = PASS, family = "north" }):toContain "own family"
		expect(problem { run = "r1", day = 1, rows = PASS, family = "west" }):toContain "unlisted judge family west"
		expect(problem { run = "r1", day = 1, rows = PASS, judge = "build-1" }):toContain "built the shot"
		expect(problem { run = "r1", day = 1, rows = PASS, sha = string.rep("0", 64) }):toContain "changed after"
		expect(compile({ { run = "r1", day = 1, rows = PASS } }, { problems = { "frame is flat" } }).problems):toEqual {
			"r1: frame is flat",
		}
	end)

	it("holds a record to what its report says", function()
		local function standing(report: string, rows: { Ruled }): string
			return compile({ { run = "r1", day = 1, rows = rows, report = report } }).standings[1].state
		end
		expect(standing("| AB-01 | PASS with notes |", PASS)):toBe "unproved"
		expect(standing("nothing", PASS)):toBe "unproved"
		expect(standing("AB-01 must be a REBUILD", PASS)):toBe "rebuild"
		expect(standing("| AB-01 | REBUILD |", {})):toBe "rebuild"
		expect(readReport "| AB-01 and AB-02 | **PASS.** clean |\n| AB-03 | BLOCKED |"):toEqual {
			["AB-01"] = "pass",
			["AB-02"] = "pass",
			["AB-03"] = "unproved",
		}
		local downgraded = compile {
			{
				run = "r1",
				day = 1,
				rows = { { id = "AB-01", verdict = "PASS", findings = { { verdict = "FAIL", detail = "it floats" } } } },
			},
		}
		expect(downgraded.standings[1].detail):toBe "r1 fail finding: it floats"
	end)

	it("reports unclaimed reports, unknown rows, unreadable records and unseen views", function()
		local result = compile({
			{ run = "r1", day = 1, rows = { { id = "AB-01", verdict = "PASS" }, { id = "AB-77", verdict = "PASS" } } },
		}, { extra = { path = "stray.md", text = "| AB-01 | FAIL |" } })
		expect(result.standings[1].state):toBe "rebuild"
		expect(result.problems):toEqual {
			"r1: rules on AB-77, which is not in the ledger",
			"stray.md: no record claims this report",
		}
		local unseen = compile({ { run = "r1", day = 1, rows = PASS } }, {
			rows = { { id = "AB-01", views = { "square" }, claimed = false } },
		})
		expect(unseen.standings[1].detail):toBe "r1 was not judged at square"
		expect(function()
			Ledger.decodeRecord { run = "r1" }
		end):toThrow "record.judgedAt"
		local blocked = compile({ { run = "r1", day = 1, rows = PASS } }, {
			rows = { { id = "AB-01", views = { "wide" }, claimed = false, blocked = "still planned" } },
			passes = 1,
		})
		expect({ blocked.standings[1].state, blocked.standings[1].detail }):toEqual { "unproved", "still planned" }
	end)

	it("leaves out records before the start time", function()
		local result = compile({ { run = "r1", day = 1, rows = PASS } }, { since = "2026-01-02T00:00:00Z" })
		expect({ result.standings[1].state, result.problems }):toEqual { "unjudged", {} }
	end)

	it("writes a dashboard and a patch that git accepts in shape", function()
		local result = compile { { run = "r1", day = 1, rows = PASS } }
		local text = Ledger.dashboard("Rows", result, function(id: string): string
			return string.sub(id, 1, 2)
		end)
		expect(text):toContain "**0/1 cleared.**"
		expect(text):toContain "| AB | 0 | 1 | 0 | 0 | 0 |"
		local line = "| AB-01 | opens \\| closes | open |"
		expect(Ledger.restate(line, "pass: r1")):toBe "| AB-01 | opens \\| closes | pass: r1 |"
		expect(Ledger.diff({ path = "l.md", text = "a\nb\nc\nd\n" }, { [2] = "B" }, 1)):toBe "--- a/l.md\n+++ b/l.md\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n"
		expect(Ledger.diff({ path = "l.md", text = "a\nb" }, { [2] = "B" }, 0)):toBe "--- a/l.md\n+++ b/l.md\n@@ -2,1 +2,1 @@\n-b\n\\ No newline at end of file\n+B\n\\ No newline at end of file\n"
		expect(Ledger.diff({ path = "l.md", text = "a\n" }, {})):toBe ""
	end)

	it("memoizes passing verification results by record identity and media digest", function()
		local stored: { [string]: AgentEval.LedgerEvidence } = {}
		local digest: string? = "sha-v1"
		local calls, problems = 0, {}
		local verify = Ledger.cachedVerify(function(record): AgentEval.LedgerEvidence
			calls += 1
			return { views = { wide = true, tall = true }, marks = { record.run }, problems = problems }
		end, {
			store = {
				get = function(key: string): AgentEval.LedgerEvidence?
					return stored[key]
				end,
				set = function(key: string, evidence: AgentEval.LedgerEvidence)
					stored[key] = evidence
				end,
			},
			mediaDigest = function(): string?
				return digest
			end,
		})
		local reportText = "| AB-01 | PASS |"
		local record = Ledger.decodeRecord {
			run = "r1",
			judgedAt = "2026-01-01T10:00:00Z",
			commit = string.rep("a", 40),
			builder = { family = "north", session = "build-1" },
			judge = { family = "south", session = "judge-1" },
			report = "r1.md",
			reportSha256 = Lute.sha256(reportText),
			captures = { { directory = "captures/r1", view = "wide" } },
			rows = { { id = "AB-01", verdict = "PASS", views = { "wide", "tall" } } },
		}
		local first = verify(record)
		expect({ calls, first.marks }):toEqual { 1, { "r1" } }
		first.marks[1] = "mutated"
		local second = verify(record)
		expect({ calls, second.marks }):toEqual { 1, { "r1" } }

		digest = "sha-v2"
		expect(verify(record).marks):toEqual { "r1" }
		expect(calls):toBe(2)

		digest = nil
		expect(verify(record).marks):toEqual { "r1" }
		expect(calls):toBe(3)

		digest = "sha-fail"
		problems = { "flat frame" }
		expect(verify(record).problems):toEqual { "flat frame" }
		expect(verify(record).problems):toEqual { "flat frame" }
		expect(calls):toBe(5)

		for key, value in stored do
			value.problems = { "poisoned" }
			stored[key] = value
		end
		digest = "sha-v1"
		problems = {}
		expect(verify(record).problems):toEqual {}
		expect(calls):toBe(6)
	end)
end)

return nil
