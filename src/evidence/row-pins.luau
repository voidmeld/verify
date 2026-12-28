--!strict

local Shape = require "../core/shape"

export type Row = {
	id: string,
	file: string,
	line: number,
	source: string,
	cells: { string },
	passing: boolean,
	contradicted: boolean,
	pins: { string },
	planned: boolean,
}
export type Format = {
	read id: string,
	read minimumCells: number?,
	read pinCell: number?,
	read statusCell: number?,
	read plannedMarker: string?,
	read passing: ((status: string) -> boolean)?,
	read contradictions: { string }?,
}
export type Finding = { id: string, file: string, line: number, code: string, detail: string }
export type Policy = {
	read known: { read [string]: boolean },
	read baseline: number?,
	read mustExist: ((pin: string) -> boolean)?,
}
export type Verdict = { ok: boolean, findings: { Finding }, unpinned: { string }, total: number, baseline: number }

local CONTRADICTIONS = { "fail", "failed", "failing", "rebuild", "unmeasured", "unproved", "blocked" }

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or text
end

local function cells(line: string): { string }
	local body = string.gsub(trim(line), "\\|", "\0")
	body = string.gsub(string.gsub(body, "^|", ""), "|$", "")
	local out: { string } = {}
	for index, cell in string.split(body, "|") do
		out[index] = trim((string.gsub(cell, "%z", "\\|")))
	end
	return out
end

local function passes(status: string): boolean
	return string.match(string.lower(status), "^%W*pass%f[%W]") ~= nil
		or string.match(string.lower(status), "^%W*passed%f[%W]") ~= nil
end

local function mentions(status: string, words: { string }): boolean
	local plain = " " .. string.gsub(string.lower(status), "[^%w]+", " ") .. " "
	for _, word in words do
		if string.find(plain, " " .. string.lower(word) .. " ", 1, true) ~= nil then
			return true
		end
	end
	return false
end

local function at(row: { string }, index: number): string
	return row[if index < 0 then #row + 1 + index else index] or ""
end

local function rows(text: string, file: string, format: Format): { Row }
	Shape.requiredString(format.id, "row format id")
	local least = Shape.positiveInteger(format.minimumCells, 3, "row format minimumCells")
	local pinCell, statusCell = format.pinCell or -2, format.statusCell or -1
	assert(pinCell ~= 0 and statusCell ~= 0, "row format cells count from 1, or from -1 at the end")
	local passing, marker = format.passing or passes, format.plannedMarker
	local out: { Row } = {}
	for number, line in string.split(text, "\n") do
		if string.match(line, "^%s*|") == nil then
			continue
		end
		local found = cells(line)
		if #found < least or string.match(found[1], "^" .. format.id .. "$") == nil then
			continue
		end
		local cited, status = at(found, pinCell), at(found, statusCell)
		local planned = if marker ~= nil then string.find(cited, marker, 1, true) else nil
		local pins: { string } = {}
		for pin in string.gmatch(if planned ~= nil then string.sub(cited, 1, planned - 1) else cited, "`([^`]+)`") do
			pins[#pins + 1] = pin
		end
		local passed = passing(status)
		out[#out + 1] = {
			id = found[1],
			file = file,
			line = number,
			source = string.gsub(line, "\r$", ""),
			cells = found,
			passing = passed,
			contradicted = passed and mentions(status, format.contradictions or CONTRADICTIONS),
			pins = pins,
			planned = planned ~= nil,
		}
	end
	return out
end

local function pinned(row: Row, known: { read [string]: boolean }): boolean
	if #row.pins == 0 or (row.passing and row.planned) then
		return false
	end
	for _, pin in row.pins do
		local exists = known[pin] == true
		if exists ~= row.passing then
			return exists
		end
	end
	return row.passing
end

local function judge(list: { Row }, policy: Policy): Verdict
	local baseline = policy.baseline or 0
	assert(Shape.nonnegativeInteger(baseline), "the unpinned baseline must be a nonnegative integer")
	local findings: { Finding }, unpinned: { string } = {}, {}
	local seen: { [string]: boolean } = {}
	local function find(row: Row, code: string, detail: string)
		findings[#findings + 1] = { id = row.id, file = row.file, line = row.line, code = code, detail = detail }
	end
	for _, row in list do
		if seen[row.id] then
			find(row, "duplicate-row", "another row has the same id")
		end
		seen[row.id] = true
		local gone: { string } = {}
		for _, pin in row.pins do
			if policy.known[pin] ~= true and (row.passing or (policy.mustExist ~= nil and policy.mustExist(pin))) then
				gone[#gone + 1] = pin
			end
		end
		if #gone > 0 then
			find(row, "missing-pin", "nothing provides " .. table.concat(gone, ", "))
		end
		if row.contradicted then
			find(row, "contradicted-pass", "the passing status also names an unmet view or check")
		end
		if not pinned(row, policy.known) then
			unpinned[#unpinned + 1] = row.id
			if row.passing and #gone == 0 then
				find(
					row,
					"unpinned-pass",
					if row.planned then "a passing row still lists planned pins" else "a passing row cites no pin"
				)
			end
		end
	end
	return {
		ok = #findings == 0 and #unpinned <= baseline,
		findings = findings,
		unpinned = unpinned,
		total = #list,
		baseline = baseline,
	}
end

local function explain(verdict: Verdict): string
	local lines: { string } = {}
	for _, finding in verdict.findings do
		lines[#lines + 1] = ("%s:%d: [%s] %s: %s"):format(
			finding.file,
			finding.line,
			finding.code,
			finding.id,
			finding.detail
		)
	end
	local count = #verdict.unpinned
	lines[#lines + 1] = ("row-pins: %s, %d of %d rows unpinned (baseline %d)%s"):format(
		if verdict.ok then "ok" else "refused",
		count,
		verdict.total,
		verdict.baseline,
		if count > verdict.baseline
			then ": " .. table.concat(verdict.unpinned, " ")
			elseif count < verdict.baseline then ("; lower the baseline to %d"):format(count)
			else ""
	)
	return table.concat(lines, "\n")
end

return table.freeze { cells = cells, rows = rows, pinned = pinned, judge = judge, explain = explain }
