--!strict

local fs = require "@std/fs"
local Checks = require "../scenario/checks"
local Metrics = require "../scenario/metrics"
local RunRecord = require "../scenario/run-record"
local Shape = require "../core/shape"
local Wire = require "./wire"

export type Saved = {
	path: string,
	scenarioId: string?,
	viewport: string?,
	case: { [string]: string },
	run: RunRecord.Record & { read measurements: { [string]: Metrics.Summary } },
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
	local run = {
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

return table.freeze { read = read }
