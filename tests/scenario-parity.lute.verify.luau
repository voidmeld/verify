--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Core = require "../src/core"
local Lute = require "../src/lute"
local Scenario = require "../src/scenario"
local temporary = require "./temporary"

local Parity = Scenario.parity

local function run(checks: { [string]: boolean }, measurements: { [string]: { number } }?): Scenario.ParityRun
	local rows: { Scenario.CheckRow } = {}
	local passed = true
	for name, ok in checks do
		passed = passed and ok
		table.insert(rows, { name = name, ok = ok, detail = "" })
	end
	return {
		status = "done",
		ok = passed,
		checks = rows,
		measurements = Scenario.metrics.reduceAll(measurements or {}),
	}
end

local function rowOf(report: Scenario.ParityReport, name: string): Scenario.ParityRow
	for _, row in report.rows do
		if row.name == name then
			return row
		end
	end
	error("no row for " .. name, 0)
end

local function refusal(work: () -> ()): string
	local ok, reason: unknown = pcall(work)
	expect(ok):toBe(false)
	return tostring(reason)
end

describe("parity between repeated runs", function()
	it("accepts a candidate inside the spread of the reference runs", function()
		local report = Parity.compare({
			run({ arrives = true }, { gap = { 1.0, 2.0 } }),
			run({ arrives = true }, { gap = { 1.2, 2.2 } }),
		}, { run({ arrives = true }, { gap = { 1.3, 2.3 } }) })
		expect(report.failures):toEqual {}
		expect(report.ok):toBe(true)
		expect(rowOf(report, "arrives").status):toBe "same"
		local fields: { Scenario.ParityField } = rowOf(report, "gap").fields or {}
		expect(#fields):toBe(4)
		expect({ fields[1].field, fields[2].field, fields[3].field, fields[4].field }):toEqual {
			"count",
			"mean",
			"p90",
			"max",
		}
		expect(math.abs(fields[2].low - 1.3) < 1e-9 and math.abs(fields[2].high - 1.9) < 1e-9):toBe(true)
	end)

	it("fails count, mean, p90 and max outside the noise floor and names each one", function()
		local reference = { run({}, { gap = { 1, 2 } }), run({}, { gap = { 1, 2 } }) }
		local report = Parity.compare(reference, { run({}, { gap = { 1, 2, 9 } }) })
		expect(report.ok):toBe(false)
		expect(report.failures):toEqual {
			"measurement gap differs: count=3 outside 2 to 2; mean=4 outside 1.5 to 1.5; "
				.. "p90=9 outside 2 to 2; max=9 outside 2 to 2",
		}
		local within = Parity.compare(reference, { run({}, { gap = { 1, 2.1 } }) }, { tolerances = { gap = 0.1 } })
		expect(within.ok):toBe(true)
		expect(Parity.compare(reference, { run({}, { gap = { 1, 2.1 } }) }).ok):toBe(false)
	end)

	it("lets the caller widen or remove the noise margin", function()
		local reference = { run({}, { gap = { 10 } }), run({}, { gap = { 12 } }) }
		local candidate = { run({}, { gap = { 13 } }) }
		expect(Parity.compare(reference, candidate).ok):toBe(true)
		expect(Parity.compare(reference, candidate, { noise = 0 }).ok):toBe(false)
		expect(Parity.compare(reference, { run({}, { gap = { 16 } }) }, { noise = 2 }).ok):toBe(true)
	end)

	it("fails a verdict that no reference run gave, in both directions", function()
		local reference = { run { fast = true, fair = false }, run { fast = true, fair = false } }
		local report = Parity.compare(reference, { run { fast = false, fair = true } })
		expect(report.failures):toEqual {
			"check fair differs: passed, but every reference run failed",
			"check fast differs: failed, but every reference run passed",
		}
		local unsteady = Parity.compare({ run { fast = true }, run { fast = false } }, { run { fast = false } })
		expect(unsteady.ok):toBe(true)
		expect(rowOf(unsteady, "fast").detail):toBe "the reference runs disagree"
	end)

	it("fails a check or measurement without a counterpart unless it is listed with a reason", function()
		local reference = {
			run({ fast = true, legacy = true }, { gap = { 1 }, heat = { 1 } }),
			run({ fast = true, legacy = true }, { gap = { 1 }, heat = { 1 } }),
		}
		local candidate = { run({ fast = true, extra = true }, { gap = { 1 } }) }
		local report = Parity.compare(reference, candidate)
		expect(report.failures):toEqual {
			"check legacy missing: no candidate run has legacy",
			"measurement heat missing: no candidate run has heat",
		}
		expect(rowOf(report, "extra").status):toBe "added"
		local listed = Parity.compare(reference, candidate, {
			absent = { checks = { legacy = "covered by fast" }, measurements = { heat = "the meter was removed" } },
		})
		expect(listed.ok):toBe(true)
		expect({ rowOf(listed, "legacy").status, rowOf(listed, "legacy").detail }):toEqual {
			"excused",
			"covered by fast",
		}
		expect(refusal(function()
			Parity.compare(reference, candidate, { absent = { checks = { legacy = " " } } })
		end)):toContain "absent check legacy must be a nonempty string"
	end)

	it("fails a listed name that is stale and a check that only some candidate runs have", function()
		local reference = { run { fast = true, fair = true }, run { fast = true, fair = true } }
		local report = Parity.compare(reference, { run { fast = true, fair = true }, run { fast = true } }, {
			absent = { checks = { fast = "gone", never = "gone" } },
		})
		expect(report.failures):toEqual {
			"check fair missing: 1 of 2 candidate runs have it",
			"check fast is listed as absent, but a candidate run has it",
			"check never is listed as absent, but no reference run has it",
		}
	end)

	it("follows a renamed check and refuses two names for one counterpart", function()
		local reference = { run { fast = true, quick = true }, run { fast = true, quick = true } }
		local report = Parity.compare(reference, { run { walks_fast = true, quick = true } }, {
			renamed = { checks = { fast = "walks_fast" } },
		})
		expect(report.ok):toBe(true)
		expect(rowOf(report, "fast").counterpart):toBe "walks_fast"
		expect(Parity.format(report)):toContain "| check | fast → walks_fast | same |"
		expect(refusal(function()
			Parity.compare(reference, { run { quick = true } }, { renamed = { checks = { fast = "quick" } } })
		end)):toContain "the checks fast and quick share the counterpart quick"
	end)

	it("refuses a single reference run and evidence without content", function()
		local one = run { fast = true }
		expect(refusal(function()
			Parity.compare({ one }, { one })
		end)):toContain "at least two reference runs"
		expect(refusal(function()
			Parity.compare({ run {}, run {} }, { one })
		end)):toContain "hold no checks and no measurements"
		expect(refusal(function()
			Parity.compare({ one, one }, { one }, { tolerances = { gap = 1 } })
		end)):toContain "gap names no reference measurement"
	end)

	it("refuses a run that did not finish or whose verdict contradicts its checks", function()
		local good = run { fast = true }
		local timedOut: Scenario.ParityRun =
			{ status = "timed_out", ok = false, checks = { { name = "fast", ok = false, detail = "" } } }
		expect(refusal(function()
			Parity.compare({ timedOut, timedOut }, { timedOut })
		end)):toBe "reference run 1 is no evidence: the drive ended timed_out: no detail"
		expect(refusal(function()
			Parity.compare({ good, good }, { timedOut })
		end)):toBe "candidate run 1 is no evidence: the drive ended timed_out: no detail"
		expect(refusal(function()
			Parity.compare({ good, good }, {
				{ status = "done", ok = true, checks = { { name = "fast", ok = false, detail = "" } } },
			})
		end)):toContain "the run passed although these checks failed: fast"
	end)
end)

local function save(root: string, name: string, change: { [string]: unknown }): string
	local fields: { [string]: unknown } = {
		ok = true,
		status = "done",
		scenarioId = "tour",
		viewport = "desktop",
		case = { hour = 13 },
		checks = { { name = "fast", ok = true, detail = "" } },
		measurements = { gap = { count = 2, mean = 1, p90 = 1, max = 1, over = 0, min = 1 } },
	}
	for key, value in change do
		fields[key] = value
	end
	local path = root .. "/" .. name .. ".json"
	fs.writeStringToFile(path, Lute.encode(fields))
	return path
end

describe("parity between saved receipts", function()
	it("compares run files and writes the report", function(_, context: Core.Context)
		local root = temporary(context, "verify-parity")
		local options: Lute.ScenarioParityOptions = {
			reference = { save(root, "a", {}), save(root, "b", {}) },
			candidate = {
				save(root, "c", {
					ok = false,
					detail = "check fast: too slow",
					checks = { { name = "fast", ok = false, detail = "too slow" } },
				}),
			},
			directory = root .. "/report",
		}
		local report = Lute.scenario.parity(options)
		expect(report.failures):toEqual { "check fast differs: failed, but every reference run passed" }
		expect(fs.readFileToString(root .. "/report/parity.md")):toContain "| check | fast | differs |"
		expect(fs.readFileToString(root .. "/report/parity.md")):toContain "| measurement | gap | same | p90 | 1 | 1 |"
		expect(fs.readFileToString(root .. "/report/parity.json")):toContain "every reference run passed"
	end)

	it("refuses receipts that ran elsewhere, stopped early, broke outside their checks or repeat", function(_, context)
		local root = temporary(context, "verify-parity-refusal")
		local reference = { save(root, "a", {}), save(root, "b", {}) }
		local function refused(candidate: string): string
			return refusal(function()
				Lute.scenario.parity { reference = reference, candidate = { candidate } }
			end)
		end
		expect(refused(save(root, "night", { case = { hour = 22 } }))):toContain "ran at viewport desktop, hour 22"
		expect(refused(save(root, "phone", { viewport = "phone" }))):toContain "ran at viewport phone, hour 13"
		expect(refused(save(root, "stopped", { ok = false, stage = "attach", detail = "no Studio" }))):toContain "stopped at attach: no Studio"
		expect(refused(save(root, "drive", { ok = false, detail = "Play did not stop" }))):toContain "failed outside its checks: Play did not stop"
		local failed = { { name = "fast", ok = false, detail = "nothing reported this check" } }
		expect(refused(save(root, "silent", { ok = false, checks = failed, unreported = { "fast" } }))):toContain "nothing reported fast"
		expect(refused(save(root, "late", { ok = false, checks = failed, unusable = { "Play did not stop" } }))):toContain "the run is no evidence: Play did not stop"
		local late = save(root, "timed-out", { ok = false, status = "timed_out", checks = failed, detail = "too slow" })
		expect(refused(late)):toContain "the drive ended timed_out: too slow"
		expect(refusal(function()
			Lute.scenario.readRun(late)
		end)):toContain "the drive ended timed_out: too slow"
		expect(refused(reference[1])):toContain "counts once"
	end)
end)

return nil
