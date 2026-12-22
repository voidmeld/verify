--!strict

local Checks = require "./checks"
local Metrics = require "./metrics"
local RunRecord = require "./run-record"
local Shape = require "../core/shape"

export type Run = RunRecord.Record & { read measurements: { read [string]: Metrics.Summary }? }
export type Names = {
	read checks: { read [string]: string }?,
	read measurements: { read [string]: string }?,
}
export type Options = {
	read noise: number?,
	read tolerance: number?,
	read tolerances: { read [string]: number }?,
	read absent: Names?,
	read renamed: Names?,
}
export type Field = {
	field: string,
	reference: number,
	candidate: number,
	low: number,
	high: number,
	ok: boolean,
}
export type Kind = "check" | "measurement"
export type Status = "same" | "differs" | "missing" | "excused" | "added"
export type Row = {
	kind: Kind,
	name: string,
	counterpart: string?,
	status: Status,
	detail: string,
	fields: { Field }?,
}
export type Report = { ok: boolean, rows: { Row }, failures: { string } }

type Verdicts = { [string]: { boolean } }
type Readings = { [string]: { Metrics.Summary } }
type Named = { [string]: string }

local FIELDS = table.freeze { "count", "mean", "p90", "max" }
local MINIMUM_REFERENCES = 2

local function shown(value: number): string
	return ("%.6g"):format(value)
end

local function checkUsable(runs: { read [number]: Run }, label: string)
	for index, run in runs do
		local problem = RunRecord.refusal(run)
		if problem ~= nil then
			error(("%s run %d is no evidence: %s"):format(label, index, problem), 0)
		end
	end
end

local function verdictsOf(runs: { read [number]: Run }, label: string): Verdicts
	local out: Verdicts = {}
	for _, run in runs do
		local seen: { [string]: boolean } = {}
		local rows: { read [number]: Checks.Row } = run.checks or {}
		for _, row in rows do
			assert(not seen[row.name], ("a %s run has two rows for the check %s"):format(label, row.name))
			seen[row.name] = true
			local list = out[row.name] or {}
			out[row.name] = list
			table.insert(list, row.ok)
		end
	end
	return out
end

local function readingsOf(runs: { read [number]: Run }): Readings
	local out: Readings = {}
	for _, run in runs do
		for name, reading in run.measurements or {} do
			local list = out[name] or {}
			out[name] = list
			table.insert(list, reading)
		end
	end
	return out
end

local function valueOf(reading: Metrics.Summary, field: string): number
	if field == "count" then
		return reading.count
	elseif field == "mean" then
		return reading.mean
	elseif field == "p90" then
		return reading.p90
	end
	return reading.max
end

local function spread(readings: { Metrics.Summary }, field: string): (number, number, number)
	local low, high, sum = math.huge, -math.huge, 0
	for _, reading in readings do
		local value = valueOf(reading, field)
		low, high, sum = math.min(low, value), math.max(high, value), sum + value
	end
	return low, high, sum / #readings
end

local function compareVerdicts(reference: { boolean }, candidate: { boolean }): (boolean, string)
	local passed, failed = table.find(reference, true) ~= nil, table.find(reference, false) ~= nil
	for _, ok in candidate do
		if ok and not passed then
			return false, "passed, but every reference run failed"
		elseif not ok and not failed then
			return false, "failed, but every reference run passed"
		end
	end
	return true, if passed and failed then "the reference runs disagree" else ""
end

local function compareReadings(
	reference: { Metrics.Summary },
	candidate: { Metrics.Summary },
	noise: number,
	tolerance: number
): (boolean, string, { Field })
	local fields: { Field } = {}
	local broken: { string } = {}
	for _, name in FIELDS do
		local low, high, mean = spread(reference, name)
		local _, _, value = spread(candidate, name)
		local slack = math.max((high - low) * noise, math.abs(mean) * tolerance)
		local field: Field = {
			field = name,
			reference = mean,
			candidate = value,
			low = low - slack,
			high = high + slack,
			ok = false,
		}
		field.ok = value >= field.low and value <= field.high
		table.insert(fields, field)
		if not field.ok then
			table.insert(
				broken,
				("%s=%s outside %s to %s"):format(name, shown(value), shown(field.low), shown(field.high))
			)
		end
	end
	return #broken == 0, table.concat(broken, "; "), fields
end

local function checkedNames(names: { read [string]: string }?, label: string): Named
	local copied: Named = {}
	local given: { read [string]: string } = names or {}
	for name, text in given do
		copied[name] = Shape.nonemptyText(text, label .. " " .. name)
	end
	return copied
end

type Pairing = {
	kind: Kind,
	names: { string },
	others: { string },
	referenceCounts: { [string]: number },
	candidateCounts: { [string]: number },
	absent: Named,
	renamed: Named,
	compare: (name: string, counterpart: string) -> (boolean, string, { Field }?),
}

local function pair(report: Report, pairing: Pairing, references: number, candidates: number)
	local kind = pairing.kind
	local claimed: { [string]: string } = {}
	local function add(name: string, status: Status, detail: string, counterpart: string?, fields: { Field }?)
		local row: Row = {
			kind = kind,
			name = name,
			counterpart = counterpart,
			status = status,
			detail = detail,
			fields = fields,
		}
		table.insert(report.rows, row)
		if status == "differs" or status == "missing" then
			table.insert(report.failures, ("%s %s %s: %s"):format(kind, name, status, detail))
		end
	end
	local function stale(name: string, detail: string)
		table.insert(report.failures, ("%s %s %s"):format(kind, name, detail))
	end
	for _, name in pairing.names do
		local counterpart = pairing.renamed[name] or name
		local owner = claimed[counterpart]
		assert(
			owner == nil,
			("the %ss %s and %s share the counterpart %s"):format(kind, owner or "", name, counterpart)
		)
		claimed[counterpart] = name
		local found = pairing.candidateCounts[counterpart] or 0
		local reason = pairing.absent[name]
		if found == 0 then
			if reason ~= nil then
				add(name, "excused", reason)
			else
				add(name, "missing", ("no candidate run has %s"):format(counterpart))
			end
			continue
		end
		if reason ~= nil then
			stale(name, "is listed as absent, but a candidate run has it")
		end
		if found < candidates and pairing.referenceCounts[name] == references then
			add(name, "missing", ("%d of %d candidate runs have it"):format(found, candidates), counterpart)
			continue
		end
		local ok, detail, fields = pairing.compare(name, counterpart)
		add(name, if ok then "same" else "differs", detail, counterpart, fields)
	end
	for _, name in pairing.others do
		if claimed[name] == nil then
			add(name, "added", "no reference run has it")
		end
	end
	for _, listed in { { names = pairing.absent, label = "absent" }, { names = pairing.renamed, label = "renamed" } } do
		for _, name in Shape.sortedKeys(listed.names) do
			if pairing.referenceCounts[name] == nil then
				stale(name, ("is listed as %s, but no reference run has it"):format(listed.label))
			end
		end
	end
end

local function counts<T>(map: { [string]: { T } }): { [string]: number }
	local out: { [string]: number } = {}
	for name, list in map do
		out[name] = #list
	end
	return out
end

local function compare(reference: { read [number]: Run }, candidate: { read [number]: Run }, options: Options?): Report
	local settings: Options = options or {}
	assert(
		#reference >= MINIMUM_REFERENCES,
		"a parity report needs at least two reference runs, because their spread is the noise floor"
	)
	assert(#candidate >= 1, "a parity report needs at least one candidate run")
	checkUsable(reference, "reference")
	checkUsable(candidate, "candidate")
	local noise = Shape.nonnegativeNumber(if settings.noise == nil then 1 else settings.noise, "parity noise")
	local tolerance = Shape.nonnegativeNumber(settings.tolerance or 0, "parity tolerance")
	local tolerances = settings.tolerances or {}
	local none: Names = {}
	local absent: Names = settings.absent or none
	local renamed: Names = settings.renamed or none
	local verdicts, otherVerdicts = verdictsOf(reference, "reference"), verdictsOf(candidate, "candidate")
	local readings, otherReadings = readingsOf(reference), readingsOf(candidate)
	assert(
		next(verdicts) ~= nil or next(readings) ~= nil,
		"the reference runs hold no checks and no measurements to compare"
	)
	for name, value in tolerances do
		Shape.nonnegativeNumber(value, "parity tolerance " .. name)
		assert(readings[name] ~= nil, "parity tolerance " .. name .. " names no reference measurement")
	end
	local report: Report = { ok = false, rows = {}, failures = {} }
	pair(report, {
		kind = "check",
		names = Shape.sortedKeys(verdicts),
		others = Shape.sortedKeys(otherVerdicts),
		referenceCounts = counts(verdicts),
		candidateCounts = counts(otherVerdicts),
		absent = checkedNames(absent.checks, "absent check"),
		renamed = checkedNames(renamed.checks, "renamed check"),
		compare = function(name: string, counterpart: string): (boolean, string, { Field }?)
			local ok, detail = compareVerdicts(verdicts[name], otherVerdicts[counterpart])
			return ok, detail, nil
		end,
	}, #reference, #candidate)
	pair(report, {
		kind = "measurement",
		names = Shape.sortedKeys(readings),
		others = Shape.sortedKeys(otherReadings),
		referenceCounts = counts(readings),
		candidateCounts = counts(otherReadings),
		absent = checkedNames(absent.measurements, "absent measurement"),
		renamed = checkedNames(renamed.measurements, "renamed measurement"),
		compare = function(name: string, counterpart: string): (boolean, string, { Field }?)
			return compareReadings(readings[name], otherReadings[counterpart], noise, tolerances[name] or tolerance)
		end,
	}, #reference, #candidate)
	report.ok = #report.failures == 0
	return report
end

local function format(report: Report): string
	local out = {
		"| kind | name | status | field | reference | candidate | allowed | detail |",
		"| --- | --- | --- | --- | --- | --- | --- | --- |",
	}
	local function add(row: Row, field: Field?)
		local cells = { row.kind, row.name, row.status, "", "", "", "", row.detail }
		if row.counterpart ~= nil and row.counterpart ~= row.name then
			cells[2] = ("%s → %s"):format(row.name, row.counterpart)
		end
		if field ~= nil then
			cells[3] = if field.ok then "same" else "differs"
			cells[4], cells[5], cells[6] = field.field, shown(field.reference), shown(field.candidate)
			cells[7], cells[8] = ("%s to %s"):format(shown(field.low), shown(field.high)), ""
		end
		for index, cell in cells do
			cells[index] = cell:gsub("|", "\\|"):gsub("%s+", " ")
		end
		table.insert(out, "| " .. table.concat(cells, " | ") .. " |")
	end
	for _, row in report.rows do
		if row.fields ~= nil then
			for _, field in row.fields do
				add(row, field)
			end
		else
			add(row)
		end
	end
	return table.concat(out, "\n")
end

return table.freeze { compare = compare, format = format }
