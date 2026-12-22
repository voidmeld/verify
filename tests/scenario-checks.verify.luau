--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Rows = require "../src/scenario/reported-rows"
local Scenario = require "../src/scenario"

local Checks, Metrics = Scenario.checks, Scenario.metrics

local function refusal(work: () -> ()): string
	local ok, reason: unknown = pcall(work)
	expect(ok):toBe(false)
	return tostring(reason)
end

local function rowOf(verdict: Scenario.CheckVerdict, name: string): Scenario.CheckRow
	for _, row in verdict.rows do
		if row.name == name then
			return row
		end
	end
	error("no row for " .. name, 0)
end

describe("metric limits in both directions", function()
	it("keeps the lowest sample and fails a value under its lower limit", function()
		local summary = Metrics.reduce { 3, 0, 5 }
		expect({ summary.min, summary.max, summary.count }):toEqual { 0, 5, 3 }
		local ok, reason = Metrics.judge("hits", summary, { min = 1 })
		expect(ok):toBe(false)
		expect(reason):toBe "hits min=0 under the limit 1"
		expect((Metrics.judge("hits", summary, { min = 0, max = 5 }))):toBe(true)
		expect((Metrics.judge("hits", Metrics.reduce { 0 }, { min = 1 }))):toBe(false)
	end)

	it("names every broken limit of a metric", function()
		local _, reason = Metrics.judge("gap", Metrics.reduce { -2, 9 }, { min = 0, max = 5, mean = 1 })
		expect(reason):toBe "gap mean=3.5 over the limit 1; gap max=9 over the limit 5; gap min=-2 under the limit 0"
	end)

	it("fails an empty or absent series, and a series with too few samples", function()
		local empty = Metrics.reduceAll { hits = {} }
		local judged = Metrics.report(empty, { hits = { max = 3 }, falls = {} })
		expect(judged.ok):toBe(false)
		expect(judged.failures):toEqual { "falls was not measured", "hits has 0 of 1 required samples" }
		expect(Metrics.report(Metrics.reduceAll { hits = { 1 } }, { hits = { count = 2 } }).failures):toEqual {
			"hits has 1 of 2 required samples",
		}
		expect(Metrics.report(empty, { hits = { count = 0, max = 3, min = 1 } }).ok):toBe(true)
		expect(Metrics.report({}, { hits = { count = 0 } }).ok):toBe(false)
	end)

	it("fails samples that are not numbers in both limit directions", function()
		local broken = Metrics.reduce { 1, math.nan }
		expect((Metrics.judge("lift", broken, { max = 10 }))):toBe(false)
		expect((Metrics.judge("lift", broken, { min = 0 }))):toBe(false)
	end)

	it("carries the minimum in lines and tables and still reads summaries without one", function()
		local summary = Metrics.reduce { 1, 2 }
		expect(Metrics.line("hits", summary)):toBe "metric|hits|2|1.5|2|2|0|1"
		local older = { hits = { count = 2, mean = 1.5, p90 = 2, max = 2, over = 0 } }
		local judged = Metrics.report(older, { hits = { max = 2 } })
		expect(judged.ok):toBe(true)
		expect(judged.lines):toEqual { "metric|hits|2|1.5|2|2|0" }
		expect(Metrics.report(older, { hits = { min = 1 } }).failures):toEqual {
			"hits was published without its minimum",
		}
		local tableText = assert(Metrics.format { { check = "tour", lines = judged.lines } })
		local rows = string.split(tableText, "\n")
		expect(#string.split(rows[3], "|")):toBe(#string.split(rows[1], "|"))
	end)

	it("fails a limit on over when the series was reduced without a threshold", function()
		local unset = "gap was reduced without the threshold that its over limit needs"
		local samples = { 1000, 9999 }
		expect(Metrics.report({ gap = Metrics.reduce(samples) }, { gap = { over = 0 } }).failures):toEqual { unset }
		expect(Metrics.report({ gap = Metrics.reduce {} }, { gap = { count = 0, over = 0 } }).failures):toEqual { unset }
		local summary = Metrics.reduce(samples, 5000)
		expect({ summary.over, summary.threshold }):toEqual { 1, 5000 }
		expect(Metrics.report({ gap = summary }, { gap = { over = 0 } }).failures):toEqual {
			"gap over=1 over the limit 0",
		}
		expect(Metrics.report(Metrics.reduceAll({ gap = samples }, { gap = 9999 }), { gap = { over = 0 } }).ok):toBe(
			true
		)
		expect(refusal(function()
			Metrics.reduce(samples, math.nan)
		end)):toContain "finite"
	end)

	it("refuses the same limits as a declaration", function()
		local typo: { [string]: number } = { maximum = 3 }
		expect(refusal(function()
			Metrics.report({}, { gap = typo })
		end)):toContain "metric gap has an unknown limit maximum"
		expect(refusal(function()
			Metrics.report({}, { gap = { min = 2, max = 1 } })
		end)):toContain "metric gap has a min above its max"
		expect(refusal(function()
			Metrics.judge("gap", Metrics.reduce { 1 }, { count = 1.5 })
		end)):toContain "metric gap count must be a whole number"
	end)

	it("decodes published summaries and refuses a malformed one", function()
		local decoded = Metrics.decode(Metrics.reduceAll { hits = { 2 } })
		expect(decoded.hits.min):toBe(2)
		expect(refusal(function()
			Metrics.decode { hits = { count = 1 } }
		end)):toContain "hits is not a metric summary"
	end)
end)

describe("declared scenario checks", function()
	local declared = Checks.define {
		limits = {
			target_defeated = { health_end = { max = 0 }, hits = { min = 1 } },
			hero_lands = { land_gap = { min = -0.1, max = 0.15 } },
		},
		reported = { "console_clean" },
	}
	local clean: { [string]: Scenario.MetricSummary } = Metrics.reduceAll {
		health_end = { 0 },
		hits = { 3, 1 },
		land_gap = { 0.02 },
	}

	it("gives one passing row for each declared check", function()
		local verdict = Checks.judge(declared, clean, { { name = "console_clean", ok = true, detail = "0 errors" } })
		expect(verdict.ok):toBe(true)
		expect(verdict.rows):toEqual {
			{ name = "console_clean", ok = true, detail = "0 errors" },
			{ name = "hero_lands", ok = true, detail = "" },
			{ name = "target_defeated", ok = true, detail = "" },
		}
		expect(verdict.unreported):toEqual {}
		expect(verdict.failures):toEqual {}
	end)

	it("fails every declared check that nothing reported", function()
		local verdict = Checks.judge(declared, { land_gap = clean.land_gap }, nil)
		expect(verdict.ok):toBe(false)
		expect(verdict.unreported):toEqual { "console_clean", "target_defeated" }
		expect(rowOf(verdict, "console_clean")):toEqual {
			name = "console_clean",
			ok = false,
			detail = "nothing reported this check",
		}
		expect(rowOf(verdict, "target_defeated").detail):toBe "nothing reported this check; health_end was not measured; hits was not measured"
		expect(rowOf(verdict, "hero_lands").ok):toBe(true)
		expect(#Checks.judge(declared, nil, nil).unreported):toBe(3)
	end)

	it("fails a check when only some of its metrics arrived, without calling it unreported", function()
		local verdict = Checks.judge(
			declared,
			{ health_end = clean.health_end, land_gap = clean.land_gap },
			{ { name = "console_clean", ok = true } }
		)
		expect(verdict.unreported):toEqual {}
		expect(verdict.failures):toEqual { "target_defeated: hits was not measured" }
	end)

	it("fails a value of zero, a broken limit and a failed row with their details", function()
		local verdict = Checks.judge(
			declared,
			Metrics.reduceAll { health_end = { 0 }, hits = { 0 }, land_gap = { 0.4 } },
			{ { name = "console_clean", ok = false, detail = "2 errors" } }
		)
		expect(verdict.failures):toEqual {
			"console_clean: 2 errors",
			"hero_lands: land_gap max=0.4 over the limit 0.15",
			"target_defeated: hits min=0 under the limit 1",
		}
	end)

	it("fails a row that repeats and a row that no check declares", function()
		local verdict = Checks.judge(declared, clean, {
			{ name = "console_clean", ok = true },
			{ name = "console_clean", ok = true },
			{ name = "consoel_clean", ok = true },
			{ name = "hero_lands", ok = false, detail = "late" },
		})
		expect(verdict.failures):toEqual {
			"consoel_clean: a row was reported for a check that does not declare one",
			"console_clean: reported 2 times",
			"hero_lands: a row was reported for a check that does not declare one; late",
		}
	end)

	it("names a malformed measurement and does not call its check unreported", function()
		local broken = { hits = { count = 1 }, health_end = clean.health_end, land_gap = clean.land_gap }
		local verdict = Checks.judge(declared, broken, { { name = "console_clean", ok = true } })
		expect(verdict.failures):toEqual { "target_defeated: hits is not a metric summary" }
		expect(verdict.unreported):toEqual {}
	end)

	it("reads reported rows without raising and gives a reason for each malformed one", function()
		local rows: { unknown } = {
			{ name = "console_clean", ok = true },
			"console_clean",
			{ ok = true },
			{ name = "a", ok = "yes" },
			{ name = "b", ok = true, detail = 3 },
		}
		local reported, problems = Rows.parse(rows)
		expect(reported):toEqual { { name = "console_clean", ok = true } }
		expect(problems):toEqual {
			"reported row 2 is not a table",
			"reported row 3 has no name",
			"reported row a needs ok = true or false",
			"reported row b has a detail that is not text",
		}
		expect((select(2, Rows.parse "console_clean"))):toEqual { "the reported rows are not a list" }
		expect((select(2, Rows.parse(nil)))):toEqual {}
	end)

	it("judges a check by its limits and its row when it declares both", function()
		local both = Checks.define { limits = { lift = { studs = { min = 1 } } }, reported = { "lift" } }
		local summaries = Metrics.reduceAll { studs = { 2 } }
		expect(Checks.judge(both, summaries, { { name = "lift", ok = true } }).ok):toBe(true)
		local verdict = Checks.judge(both, summaries, nil)
		expect(verdict.failures):toEqual { "lift: nothing reported this check" }
		expect(verdict.unreported):toEqual {}
	end)

	it("refuses a declaration that could never fail or that has a mistyped limit", function()
		expect(refusal(function()
			Checks.define { limits = { idle = {} } }
		end)):toContain "check idle has no limits"
		expect(refusal(function()
			Checks.define {}
		end)):toContain "at least one check"
		expect(refusal(function()
			Checks.define { reported = { "a", "a" } }
		end)):toContain "twice"
		expect(refusal(function()
			Checks.define { limits = { gap = { studs = { min = 2, max = 1 } } } }
		end)):toContain "min above its max"
		expect(refusal(function()
			Checks.define { limits = { gap = { studs = { max = math.nan } } } }
		end)):toContain "finite"
		expect(refusal(function()
			Checks.define { limits = { gap = { studs = { count = 1.5 } } } }
		end)):toContain "whole number"
		local typo: { [string]: number } = { maximum = 3 }
		expect(refusal(function()
			Checks.define { limits = { gap = { studs = typo } } }
		end)):toContain "unknown limit maximum"
	end)
end)

return nil
