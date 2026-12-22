--!strict

local fs = require "@std/fs"
local Checks = require "../scenario/checks"
local Metrics = require "../scenario/metrics"
local Parity = require "../scenario/parity"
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

local function read(path: string): Saved
	local fields = Shape.record(Wire.parse(fs.readFileToString(path)), "the receipt " .. path)
	local detail = text(fields.detail) or "no detail"
	if text(fields.stage) ~= nil then
		error(("%s stopped at %s and measured nothing: %s"):format(path, text(fields.stage) or "", detail), 0)
	end
	local rows = rowsOf(fields.checks, path)
	local passed = true
	for _, row in rows do
		passed = passed and row.ok
	end
	if fields.ok ~= true and passed then
		error(("%s failed outside its checks: %s"):format(path, detail), 0)
	end
	local case: { [string]: string } = {}
	if type(fields.case) == "table" then
		for name, value in fields.case do
			case[tostring(name)] = tostring(value)
		end
	end
	return {
		path = path,
		scenarioId = text(fields.scenarioId),
		viewport = text(fields.viewport),
		case = case,
		run = { checks = rows, measurements = Metrics.decode(fields.measurements or {}) },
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
