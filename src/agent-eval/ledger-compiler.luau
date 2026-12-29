--!strict

local LedgerCache = require "./ledger-cache"
local RowPins = require "../evidence/row-pins"
local Schema = require "./schema"

export type Verdict = "pass" | "rebuild" | "unproved"
export type State = "cleared" | "partial" | "rebuild" | "unproved" | "unjudged"
export type Document = { read path: string, read text: string }
export type Row = { read id: string, read views: { string }, read claimed: boolean, read blocked: string? }
export type Seat = { family: string, session: string }
export type Capture = { directory: string, view: string }
export type Ruling = { id: string, verdict: Verdict, views: { string }, detail: string }
export type Record = {
	run: string,
	judgedAt: string,
	commit: string,
	builder: Seat,
	judge: Seat,
	report: string,
	reportSha256: string,
	captures: { Capture },
	rows: { Ruling },
}
export type Evidence = LedgerCache.Evidence
export type VerifyStore = LedgerCache.VerifyStore
export type VerifyCacheOptions = LedgerCache.VerifyCacheOptions<Record>
export type Sources = {
	read rows: { Row },
	read records: { Document },
	read reports: { Document },
	read now: string,
	read since: string?,
	read passes: number?,
	read judges: { string }?,
	read decode: (text: string) -> unknown,
	read hash: (bytes: string) -> string,
	read readReport: (report: string) -> { [string]: Verdict },
	read verify: (record: Record) -> Evidence,
}
export type Standing = { id: string, state: State, detail: string, claimed: boolean, runs: { string } }
export type Result = {
	standings: { Standing },
	problems: { string },
	promoted: { string },
	reopened: { string },
	cleared: number,
	total: number,
	complete: boolean,
}
type Entry = { record: Record, evidence: Evidence, verdict: Verdict, detail: string }

local TIME = "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"
local WORDS: { [string]: Verdict } = {
	pass = "pass",
	rebuild = "rebuild",
	fail = "rebuild",
	failed = "rebuild",
	fails = "rebuild",
	blocked = "unproved",
	hold = "unproved",
	open = "unproved",
	partial = "unproved",
	unmeasured = "unproved",
	unproved = "unproved",
	unverified = "unproved",
}
local STATES: { State } = { "cleared", "partial", "rebuild", "unproved", "unjudged" }

local function worse(first: Verdict?, second: Verdict): Verdict
	if first == "rebuild" or second == "rebuild" then
		return "rebuild"
	end
	return if first == nil or first == "pass" then second else first
end

local function matching(value: unknown, label: string, pattern: string): string
	local text = Schema.text(value, label)
	Schema.expect(string.match(text, pattern) ~= nil, label, "is malformed")
	return text
end

local function seat(value: unknown, label: string): Seat
	local raw = Schema.record(value, label)
	return {
		family = Schema.identifier(raw.family, label .. ".family"),
		session = matching(raw.session, label .. ".session", "^%S+$"),
	}
end

local function decodeRecord(value: unknown): Record
	local raw = Schema.record(value, "record")
	local seen: { [string]: boolean } = {}
	return {
		run = Schema.identifier(raw.run, "record.run"),
		judgedAt = matching(raw.judgedAt, "record.judgedAt", TIME),
		commit = matching(raw.commit, "record.commit", "^" .. string.rep("%x", 40) .. "$"),
		builder = seat(raw.builder, "record.builder"),
		judge = seat(raw.judge, "record.judge"),
		report = Schema.text(raw.report, "record.report"),
		reportSha256 = string.lower(
			matching(raw.reportSha256, "record.reportSha256", "^" .. string.rep("%x", 64) .. "$")
		),
		captures = Schema.each(raw.captures, "record.captures", nil, function(item, label): Capture
			return {
				directory = Schema.text(item.directory, label .. ".directory"),
				view = Schema.text(item.view, label .. ".view"),
			}
		end),
		rows = Schema.each(raw.rows, "record.rows", nil, function(item, label): Ruling
			local id = Schema.text(item.id, label .. ".id")
			Schema.uniqueKey(seen, id, "record.rows")
			local word = string.lower(Schema.text(item.verdict, label .. ".verdict"))
			local verdict = Schema.enum(word, label .. ".verdict", WORDS, "is not a verdict")
			local detail: string = "ruled " .. word
			for index, finding in Schema.list(item.findings, label .. ".findings") do
				local where = ("%s.findings[%d]"):format(label, index)
				local fields = Schema.record(finding, where)
				local level = string.lower(Schema.text(fields.verdict, where .. ".verdict"))
				local text = Schema.text(fields.detail, where .. ".detail")
				if level ~= "note" then
					local after = worse(verdict, Schema.enum(level, where .. ".verdict", WORDS, "is not a verdict"))
					if after ~= verdict then
						verdict = after
						detail = ("%s finding: %s"):format(level, (string.gsub(text, "%s+", " ")))
					end
				end
			end
			return { id = id, verdict = verdict, views = Schema.texts(item.views, label .. ".views"), detail = detail }
		end),
	}
end

local function spoken(cell: string): Verdict?
	local bold = string.match(cell, "^%*%*(.-)%*%*")
	local head = string.upper(bold or cell)
	local word = string.match(head, "^%s*(%u+)")
	local verdict = if word ~= nil then WORDS[string.lower(word)] else nil
	if verdict ~= "pass" then
		return verdict
	end
	local alone = bold == nil or #cell == #bold + 4 or string.sub(bold, -1) == "."
	return if alone and string.match(head, "^%s*PASS%.?%s*$") ~= nil then "pass" else "unproved"
end

local function rejects(line: string): boolean
	for _, word in { "REBUILD", "FAIL", "FAILED", "FAILS" } do
		if string.find(line, "%f[%w]" .. word .. "%f[%W]") ~= nil then
			return true
		end
	end
	return false
end

local function reportReader(idPattern: string): (report: string) -> { [string]: Verdict }
	Schema.text(idPattern, "report id pattern")
	local pattern = "%f[%w]" .. idPattern .. "%f[%W]"
	local function cited(text: string): { string }
		local ids: { string } = {}
		for id in string.gmatch(text, pattern) do
			ids[#ids + 1] = id
		end
		return ids
	end
	return function(report: string): { [string]: Verdict }
		local found: { [string]: Verdict } = {}
		for line in string.gmatch(report, "[^\r\n]+") do
			local ids: { string } = {}
			local verdict: Verdict? = if rejects(line) then "rebuild" else nil
			if string.match(line, "^%s*|") ~= nil then
				for _, cell in RowPins.cells(line) do
					if #ids == 0 then
						ids = cited(cell)
					elseif verdict == nil then
						verdict = spoken(cell)
					end
				end
			else
				ids = cited(line)
			end
			if type(verdict) == "string" then
				for _, id in ids do
					found[id] = worse(found[id], verdict)
				end
			end
		end
		return found
	end
end

local function audit(record: Record, report: string?, sources: Sources): { string }
	local issues: { string } = {}
	local function issue(condition: boolean, detail: string)
		if condition then
			issues[#issues + 1] = detail
		end
	end
	issue(record.judge.family == record.builder.family, "has a judge from the builder's own family")
	issue(record.judge.session == record.builder.session, "has a judge session that built the shot")
	issue(
		sources.judges ~= nil and table.find(sources.judges, record.judge.family) == nil,
		"names the unlisted judge family " .. record.judge.family
	)
	issue(record.judgedAt > sources.now, "is dated in the future")
	issue(#record.captures == 0, "names no capture")
	issue(report == nil, "has no report " .. record.report)
	if report ~= nil then
		issue(string.lower(sources.hash(report)) ~= record.reportSha256, "has a report that changed after the ruling")
	end
	return issues
end

local function reuse(before: Entry, after: Entry): string?
	local a, b = before.record, after.record
	if a.judgedAt >= b.judgedAt then
		return "shares its time with " .. a.run
	elseif a.judge.session == b.judge.session then
		return "reuses the judge session of " .. a.run
	elseif a.judge.session == b.builder.session or b.judge.session == a.builder.session then
		return "is judged by a session that built a shot for " .. a.run .. " or " .. b.run
	elseif a.reportSha256 == b.reportSha256 then
		return "reuses the report of " .. a.run
	end
	for _, mark in after.evidence.marks do
		if table.find(before.evidence.marks, mark) ~= nil then
			return "reuses a capture of " .. a.run
		end
	end
	return nil
end

local function settle(
	row: Row,
	record: Record,
	ruling: Ruling?,
	said: Verdict?,
	issues: { string },
	evidence: Evidence
): Entry
	local function entry(verdict: Verdict, detail: string): Entry
		return { record = record, evidence = evidence, verdict = verdict, detail = record.run .. " " .. detail }
	end
	if ruling == nil then
		local verdict: Verdict = if said == "rebuild" then "rebuild" else "unproved"
		return entry(verdict, "rules on it in the report but omits it from the record")
	elseif ruling.verdict == "rebuild" or said == "rebuild" then
		return entry("rebuild", if ruling.verdict == "rebuild" then ruling.detail else "is rejected in the report")
	elseif ruling.verdict ~= "pass" then
		return entry("unproved", ruling.detail)
	elseif said ~= "pass" then
		return entry("unproved", "has no unqualified pass in the report")
	elseif #issues > 0 then
		return entry("unproved", issues[1])
	end
	for _, view in row.views do
		if table.find(ruling.views, view) == nil then
			return entry("unproved", "was not judged at " .. view)
		elseif evidence.views[view] ~= true then
			return entry("unproved", "has no verified capture at " .. view)
		end
	end
	return entry("pass", "passed")
end

local function stand(row: Row, entries: { Entry }, held: string?, passes: number): Standing
	table.sort(entries, function(a: Entry, b: Entry): boolean
		if a.record.judgedAt ~= b.record.judgedAt then
			return a.record.judgedAt < b.record.judgedAt
		elseif (a.verdict == "pass") ~= (b.verdict == "pass") then
			return a.verdict == "pass"
		end
		return a.record.run < b.record.run
	end)
	local state: State, detail: string, streak: { Entry } = "unjudged", "has no judge run", {}
	for _, entry in entries do
		if entry.verdict ~= "pass" then
			streak, state, detail = {}, if entry.verdict == "rebuild" then "rebuild" else "unproved", entry.detail
			continue
		end
		local reused: string?, conflict = nil, 0
		for index, earlier in streak do
			local reason = reuse(earlier, entry)
			if reason ~= nil then
				reused, conflict = reason, index
			end
		end
		if reused == nil or #streak < passes then
			streak = table.move(streak, conflict + 1, #streak, 1, {})
			streak[#streak + 1] = entry
			if #streak > passes then
				table.remove(streak, 1)
			end
		end
		if #streak == passes then
			state = "cleared"
			detail = ("passed %d independent run(s) in a row"):format(passes)
		else
			state = "partial"
			detail = if reused ~= nil
				then entry.record.run .. " " .. reused
				else ("passed %d of %d independent runs"):format(#streak, passes)
		end
	end
	local blocked = if state == "cleared" then row.blocked else nil
	if held ~= nil then
		state = "rebuild"
		detail = held
	elseif blocked ~= nil then
		state = "unproved"
		detail = blocked
	end
	local runs: { string } = {}
	for _, entry in if state == "cleared" then streak else entries do
		runs[#runs + 1] = entry.record.run
	end
	return { id = row.id, state = state, detail = detail, claimed = row.claimed, runs = runs }
end

local function compile(sources: Sources): Result
	Schema.expect(string.match(sources.now, TIME) ~= nil, "sources.now", "must be a UTC time")
	Schema.expect(string.match(sources.since or sources.now, TIME) ~= nil, "sources.since", "must be a UTC time")
	local passes = Schema.number(sources.passes or 2, "sources.passes", 1, true)
	local problems: { string }, known: { [string]: Row } = {}, {}
	for _, row in sources.rows do
		if known[row.id] ~= nil then
			problems[#problems + 1] = row.id .. " appears twice in the ledger"
		elseif #row.views == 0 then
			problems[#problems + 1] = row.id .. " requires no view"
		end
		known[row.id] = row
	end
	local reports: { [string]: string } = {}
	for _, report in sources.reports do
		reports[report.path] = report.text
	end
	local records: { Record }, runs: { [string]: number }, claimed: { [string]: number } = {}, {}, {}
	for _, document in sources.records do
		local ok, record = pcall(function(): Record
			return decodeRecord(sources.decode(document.text))
		end)
		if ok then
			records[#records + 1] = record
			runs[record.run] = (runs[record.run] or 0) + 1
			claimed[record.report] = (claimed[record.report] or 0) + 1
		else
			problems[#problems + 1] = document.path .. ": " .. tostring(record)
		end
	end
	local entries: { [string]: { Entry } } = {}
	for _, record in records do
		if sources.since ~= nil and record.judgedAt < sources.since then
			continue
		end
		local report = reports[record.report]
		local issues = audit(record, report, sources)
		if runs[record.run] > 1 then
			issues[#issues + 1] = "shares its run name with another record"
		end
		if claimed[record.report] > 1 then
			issues[#issues + 1] = "shares its report with another record"
		end
		local rulings: { [string]: Ruling }, ids: { [string]: boolean }, passed = {}, {}, false
		for _, ruling in record.rows do
			rulings[ruling.id], ids[ruling.id] = ruling, true
			passed = passed or ruling.verdict == "pass"
		end
		local evidence: Evidence = { views = {}, marks = {}, problems = {} }
		if passed and #issues == 0 then
			evidence = sources.verify(record)
			issues = table.clone(evidence.problems)
		end
		for _, issue in issues do
			problems[#problems + 1] = record.run .. ": " .. issue
		end
		local said = if report ~= nil then sources.readReport(report) else {}
		for id in said do
			ids[id] = true
		end
		for _, id in Schema.sortedKeys(ids) do
			local row = known[id]
			if row == nil then
				problems[#problems + 1] = ("%s: rules on %s, which is not in the ledger"):format(record.run, id)
			else
				local list = entries[id] or {}
				entries[id] = list
				list[#list + 1] = settle(row, record, rulings[id], said[id], issues, evidence)
			end
		end
	end
	local held: { [string]: string } = {}
	for _, report in sources.reports do
		if claimed[report.path] == nil then
			problems[#problems + 1] = report.path .. ": no record claims this report"
			for id, verdict in sources.readReport(report.text) do
				if verdict ~= "pass" then
					held[id] = ("%s rules %s and no record claims it"):format(report.path, verdict)
				end
			end
		end
	end
	local result: Result = {
		standings = {},
		problems = problems,
		promoted = {},
		reopened = {},
		cleared = 0,
		total = #sources.rows,
		complete = false,
	}
	for _, id in Schema.sortedKeys(known) do
		local standing = stand(known[id], entries[id] or {}, held[id], passes)
		result.standings[#result.standings + 1] = standing
		if standing.state == "cleared" then
			result.cleared += 1
			if not standing.claimed then
				table.insert(result.promoted, id)
			end
		elseif standing.state == "rebuild" and standing.claimed then
			table.insert(result.reopened, id)
		end
	end
	result.complete = #problems == 0 and result.total > 0 and result.cleared == result.total
	return result
end

local function dashboard(title: string, result: Result, groupOf: ((id: string) -> string)?): string
	local groups: { [string]: { [string]: number } } = {}
	for _, standing in result.standings do
		local name = if groupOf ~= nil then groupOf(standing.id) else "All"
		local counts = groups[name] or {}
		groups[name] = counts
		counts[standing.state] = (counts[standing.state] or 0) + 1
	end
	local status = if result.complete then "The ledger is complete." else "The ledger is open."
	local lines = {
		"# " .. title,
		"",
		("**%d/%d cleared.** %s"):format(result.cleared, result.total, status),
		"",
		"| Group | " .. table.concat(STATES, " | ") .. " |",
		"| --- |" .. string.rep(" ---: |", #STATES),
	}
	for _, name in Schema.sortedKeys(groups) do
		local cells = { name }
		for _, state in STATES do
			cells[#cells + 1] = tostring(groups[name][state] or 0)
		end
		lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
	end
	local function section(heading: string, items: { string })
		if #items > 0 then
			table.move({ "", ("## %s (%d)"):format(heading, #items), "" }, 1, 3, #lines + 1, lines)
			for _, item in items do
				lines[#lines + 1] = "- " .. item
			end
		end
	end
	section("Problems", result.problems)
	for _, state in { "partial", "rebuild", "unproved" } do
		local items: { string } = {}
		for _, standing in result.standings do
			if standing.state == state then
				items[#items + 1] = standing.id .. ": " .. standing.detail
			end
		end
		section(state, items)
	end
	return table.concat(lines, "\n") .. "\n"
end

local function restate(line: string, status: string): string
	assert(string.find(status, "[\r\n]") == nil, "a row status must be one line")
	local body = string.match(line, "^(.-)%s*|%s*$")
	if body == nil then
		error("not a closed table row: " .. line, 0)
	end
	for at = #body, 1, -1 do
		if string.sub(body, at, at) == "|" and string.sub(body, at - 1, at - 1) ~= "\\" then
			return ("%s %s |"):format(string.sub(body, 1, at), (string.gsub(status, "|", "\\|")))
		end
	end
	error("not a table row: " .. line, 0)
end

local function diff(document: Document, edits: { [number]: string }, context: number?): string
	local around = Schema.number(context or 3, "diff context", 0, true)
	local lines = string.split(document.text, "\n")
	local terminated = lines[#lines] == ""
	if terminated then
		table.remove(lines)
	end
	local changed: { number } = {}
	for number in edits do
		assert(lines[number] ~= nil, ("%s has no line %d"):format(document.path, number))
		changed[#changed + 1] = number
	end
	if #changed == 0 then
		return ""
	end
	table.sort(changed)
	local out = { "--- a/" .. document.path, "+++ b/" .. document.path }
	local function emit(sign: string, text: string, number: number)
		out[#out + 1] = sign .. text
		if number == #lines and not terminated then
			out[#out + 1] = "\\ No newline at end of file"
		end
	end
	local index = 1
	while index <= #changed do
		local first, last = math.max(1, changed[index] - around), math.min(#lines, changed[index] + around)
		while changed[index + 1] ~= nil and changed[index + 1] - around <= last + 1 do
			index += 1
			last = math.min(#lines, changed[index] + around)
		end
		index += 1
		out[#out + 1] = ("@@ -%d,%d +%d,%d @@"):format(first, last - first + 1, first, last - first + 1)
		local number = first
		while number <= last do
			local stop = number
			while edits[stop] ~= nil do
				stop += 1
			end
			if stop == number then
				emit(" ", lines[number], number)
				number += 1
				continue
			end
			for at = number, stop - 1 do
				emit("-", lines[at], at)
			end
			for at = number, stop - 1 do
				emit("+", edits[at], at)
			end
			number = stop
		end
	end
	return table.concat(out, "\n") .. "\n"
end

local function cachedVerify(
	verify: (record: Record) -> Evidence,
	options: VerifyCacheOptions
): (record: Record) -> Evidence
	return LedgerCache.wrap(verify, options, function(record: Record): { string }
		return { record.run, record.commit, record.reportSha256 }
	end)
end

return table.freeze {
	decodeRecord = decodeRecord,
	reportReader = reportReader,
	compile = compile,
	cachedVerify = cachedVerify,
	dashboard = dashboard,
	restate = restate,
	diff = diff,
}
