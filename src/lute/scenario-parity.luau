--!strict

local fs = require "@std/fs"
local Checks = require "../scenario/checks"
local Metrics = require "../scenario/metrics"
local Parity = require "../scenario/parity"
local RunRecord = require "../scenario/run-record"
local Shape = require "../core/shape"
local Files = require "./files"
local Wire = require "./wire"

export type Saved = {
	path: string,
	scenarioId: string?,
	viewport: string?,
	case: { [string]: string },
	run: Parity.Run,
}
export type Options = {
	read reference: { read [number]: string },
	read candidate: { read [number]: string },
	read directory: string?,
	read noise: number?,
	read tolerance: number?,
	read tolerances: { read [string]: number }?,
	read absent: Parity.Names?,
	read renamed: Parity.Names?,
}

local function text(value: unknown): string?
	return if type(value) == "string" then value else nil
end

local function rowsOf(raw: unknown, path: string): { Checks.Row }
	local rows: { Checks.Row } = {}
	if type(raw) ~= "table" then
		return rows
	end
	for _, item in raw do
		local row = Shape.record(item, "a check in " .. path)
		if type(row.name) ~= "string" or type(row.ok) ~= "boolean" then
			error("a check in " .. path .. " has no name and verdict", 0)
		end
		table.insert(rows, { name = row.name, ok = row.ok, detail = text(row.detail) or "" })
	end
	return rows
end

local function namesOf(raw: unknown, label: string): { string }
	return if raw == nil then {} else Shape.copyStrings(raw, label)
end

local function read(path: string): Saved
	local fields = Shape.record(Wire.parse(fs.readFileToString(path)), "the receipt " .. path)
	local case: { [string]: string } = {}
	if type(fields.case) == "table" then
		for name, value in fields.case do
			case[tostring(name)] = tostring(value)
		end
	end
	local run: Parity.Run = {
		status = text(fields.status) or "without a status",
		ok = fields.ok == true,
		checks = rowsOf(fields.checks, path),
		unreported = namesOf(fields.unreported, "unreported in " .. path),
		unusable = namesOf(fields.unusable, "unusable in " .. path),
		stage = text(fields.stage),
		detail = text(fields.detail),
		measurements = Metrics.decode(fields.measurements or {}),
	}
	local problem = RunRecord.refusal(run)
	if problem ~= nil then
		error(("%s: %s"):format(path, problem), 0)
	end
	return {
		path = path,
		scenarioId = text(fields.scenarioId),
		viewport = text(fields.viewport),
		case = case,
		run = run,
	}
end

local function situation(saved: Saved): string
	local parts = { "viewport " .. (saved.viewport or "unset") }
	for _, name in Shape.sortedKeys(saved.case) do
		table.insert(parts, name .. " " .. saved.case[name])
	end
	return table.concat(parts, ", ")
end

local function compare(options: Options): Parity.Report
	local seen: { [string]: boolean } = {}
	local first: Saved? = nil
	local function load(paths: { read [number]: string }): { Parity.Run }
		local runs: { Parity.Run } = {}
		for _, path in paths do
			assert(not seen[path], "a receipt counts once in a parity report: " .. path)
			seen[path] = true
			local saved = read(path)
			local base = first or saved
			first = base
			if situation(saved) ~= situation(base) then
				error(("%s ran at %s, but %s ran at %s"):format(path, situation(saved), base.path, situation(base)), 0)
			end
			table.insert(runs, saved.run)
		end
		return runs
	end
	local reference, candidate = load(options.reference), load(options.candidate)
	local report = Parity.compare(reference, candidate, {
		noise = options.noise,
		tolerance = options.tolerance,
		tolerances = options.tolerances,
		absent = options.absent,
		renamed = options.renamed,
	})
	local directory = options.directory
	if directory ~= nil then
		Files.ensureDirectory(directory)
		fs.writeStringToFile(directory .. "/parity.json", Wire.pretty(report))
		fs.writeStringToFile(directory .. "/parity.md", Parity.format(report) .. "\n")
	end
	return report
end

return table.freeze { read = read, compare = compare }
