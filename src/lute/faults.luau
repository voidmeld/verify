--!strict

local fs = require "@std/fs"
local Paths = require "../core/path"
local Shape = require "../core/shape"
local Checks = require "../scenario/checks"
local Files = require "./files"
local Studio = require "./studio-scenario"
local Wire = require "./wire"

export type Fault = {
	read name: string,
	read file: string,
	read find: string,
	read replace: string,
	read caught: { read [number]: string },
	read allowed: { read [number]: string }?,
}
export type Run = {
	read checks: { read [number]: Checks.Row }?,
	read stage: string?,
	read detail: string?,
}
export type Status = "caught" | "uncaught" | "unrelated" | "broken"
export type Row = {
	name: string,
	file: string,
	status: Status,
	failed: { string },
	missed: { string },
	unrelated: { string },
	detail: string?,
}
export type Options = {
	read worktree: string,
	read directory: string,
	read faults: { read [number]: Fault },
	read run: (fault: Fault?) -> { read [number]: Run },
}
export type Outcome = { ok: boolean, rows: { Row }, uncaught: { string }, recovered: string?, detail: string? }

type Observed = { problem: string?, names: { [string]: boolean }, failed: { [string]: boolean } }
type Journal = { name: string, path: string, original: string, planted: string }

local JOURNAL = "/planted.json"

local function checkFault(fault: Fault, seen: { [string]: boolean })
	assert(fault.name ~= "" and not seen[fault.name], "faults need distinct names: " .. fault.name)
	seen[fault.name] = true
	assert(fault.find ~= "" and fault.find ~= fault.replace, "fault " .. fault.name .. " changes nothing")
	assert(#fault.caught > 0, "fault " .. fault.name .. " names no check that must catch it")
	assert(
		fault.file ~= "" and fault.file:sub(1, 1) ~= "/" and fault.file:match "^%a:" == nil,
		"fault " .. fault.name .. " needs a file relative to the worktree"
	)
end

local function observe(runs: { read [number]: Run }): Observed
	local observed: Observed = { problem = nil, names = {}, failed = {} }
	if #runs == 0 then
		observed.problem = "the run returned no receipt"
	end
	for _, run in runs do
		if run.stage ~= nil then
			observed.problem = ("the run stopped at %s: %s"):format(run.stage, run.detail or "no detail")
			break
		end
		local checks = run.checks or {}
		if #checks == 0 then
			observed.problem = "the run reported no checks: " .. (run.detail or "no detail")
			break
		end
		for _, row in checks do
			observed.names[row.name] = true
			if not row.ok then
				observed.failed[row.name] = true
			end
		end
	end
	return observed
end

local function readJournal(path: string): Journal
	local fields = Shape.record(Wire.parse(fs.readFileToString(path)), "planted fault")
	return {
		name = Shape.checkedString(fields.name),
		path = Shape.checkedString(fields.path),
		original = Shape.checkedString(fields.original),
		planted = Shape.checkedString(fields.planted),
	}
end

local function restore(directory: string): string?
	local journalPath = directory .. JOURNAL
	if not fs.exists(journalPath) then
		return nil
	end
	local journal = readJournal(journalPath)
	local current = fs.readFileToString(journal.path)
	if current == journal.planted then
		Files.writeArtifact(journal.path, journal.original)
	elseif current ~= journal.original then
		error(
			("%s changed while the fault %s was planted; restore it by hand, then delete %s"):format(
				journal.path,
				journal.name,
				journalPath
			),
			0
		)
	end
	fs.remove(journalPath)
	return journal.name
end

local function occurrences(source: string, find: string): (number, number)
	local count, first, from = 0, 0, 1
	while true do
		local at, last = string.find(source, find, from, true)
		if at == nil or last == nil then
			return count, first
		end
		count += 1
		first = if count == 1 then at else first
		from = last + 1
	end
end

local function plant(options: Options, fault: Fault)
	local file = Paths.collapse(fault.file, "fault " .. fault.name .. " leaves the worktree")
	local path = Files.absolute(options.worktree) .. "/" .. file
	local original = fs.readFileToString(path)
	local count, at = occurrences(original, fault.find)
	if count ~= 1 then
		error(("the text to replace occurs %d times in %s; it must occur once"):format(count, fault.file), 0)
	end
	local planted = original:sub(1, at - 1) .. fault.replace .. original:sub(at + #fault.find)
	fs.writeStringToFile(
		options.directory .. JOURNAL,
		Wire.encode { name = fault.name, path = path, original = original, planted = planted }
	)
	Files.writeArtifact(path, planted)
end

local function sorted(names: { [string]: boolean }): { string }
	return Shape.sortedKeys(names)
end

local function grade(fault: Fault, observed: Observed): Row
	local row: Row = {
		name = fault.name,
		file = fault.file,
		status = "caught",
		failed = sorted(observed.failed),
		missed = {},
		unrelated = {},
	}
	if observed.problem ~= nil then
		row.status, row.detail = "broken", observed.problem
		return row
	end
	local expected: { [string]: boolean } = {}
	for _, name in fault.allowed or {} do
		expected[name] = true
	end
	for _, name in fault.caught do
		expected[name] = true
		if not observed.failed[name] then
			table.insert(row.missed, name)
		end
	end
	for _, name in row.failed do
		if not expected[name] then
			table.insert(row.unrelated, name)
		end
	end
	if #row.missed > 0 then
		row.status, row.detail = "uncaught", "still passed: " .. table.concat(row.missed, ", ")
	elseif #row.unrelated > 0 then
		row.status, row.detail = "unrelated", "also failed: " .. table.concat(row.unrelated, ", ")
	end
	return row
end

local function attempt(options: Options, fault: Fault, known: { [string]: boolean }): Row
	local function broken(detail: string): Row
		return {
			name = fault.name,
			file = fault.file,
			status = "broken",
			failed = {},
			missed = {},
			unrelated = {},
			detail = detail,
		}
	end
	for _, name in fault.caught do
		if not known[name] then
			return broken(("the clean run has no check named %s"):format(name))
		end
	end
	local ran, observed = pcall(function(): Observed
		plant(options, fault)
		return observe(options.run(fault))
	end)
	restore(options.directory)
	return if ran then grade(fault, observed) else broken(tostring(observed))
end

local function finish(options: Options, outcome: Outcome): Outcome
	fs.writeStringToFile(options.directory .. "/faults.json", Wire.pretty(outcome))
	return outcome
end

local function run(options: Options): Outcome
	assert(#options.faults > 0, "a fault run needs at least one fault")
	local seen: { [string]: boolean } = {}
	for _, fault in options.faults do
		checkFault(fault, seen)
	end
	Files.ensureDirectory(options.directory)
	local outcome: Outcome = { ok = false, rows = {}, uncaught = {}, recovered = restore(options.directory) }
	local ran, clean = pcall(function(): Observed
		return observe(options.run(nil))
	end)
	if not ran then
		outcome.detail = "the clean run raised: " .. tostring(clean)
		return finish(options, outcome)
	end
	local failed = sorted(clean.failed)
	if clean.problem ~= nil or #failed > 0 then
		outcome.detail = "the clean run did not pass: " .. (clean.problem or table.concat(failed, ", "))
		return finish(options, outcome)
	end
	outcome.ok = true
	for _, fault in options.faults do
		local row = attempt(options, fault, clean.names)
		table.insert(outcome.rows, row)
		if row.status ~= "caught" then
			outcome.ok = false
		end
		if row.status == "uncaught" then
			table.insert(outcome.uncaught, row.name)
		end
	end
	return finish(options, outcome)
end

local function fromSweep(sweep: Studio.Sweep): { Run }
	local runs: { Run } = {}
	for _, entry in sweep.entries do
		local receipt = entry.receipt
		table.insert(
			runs,
			if receipt ~= nil
				then { checks = receipt.checks, stage = receipt.stage, detail = receipt.detail }
				else { stage = "reserve", detail = entry.detail }
		)
	end
	return runs
end

return table.freeze { run = run, restore = restore, fromSweep = fromSweep }
