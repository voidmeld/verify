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

local function text(v: unknown): string?
	return if type(v) == "string" then v else nil
end

local function read(path: string): Saved
	local fields = Shape.record(Wire.parse(fs.readFileToString(path)), "the receipt " .. path)
	local case: { [string]: string } = {}
	if type(fields.case) == "table" then
		for k, v in fields.case do
			case[tostring(k)] = tostring(v)
		end
	end
	local rows: { Checks.Row } = {}
	if type(fields.checks) == "table" then
		for _, item in fields.checks do
			local row = Shape.record(item, "a check in " .. path)
			if type(row.name) ~= "string" or type(row.ok) ~= "boolean" then
				error("a check in " .. path .. " has no name and verdict", 0)
			end
			rows[#rows + 1] = { name = row.name, ok = row.ok, detail = text(row.detail) or "" }
		end
	end
	local run = {
		status = text(fields.status) or "without a status",
		ok = fields.ok == true,
		checks = rows,
		unreported = if fields.unreported == nil
			then {}
			else Shape.copyStrings(fields.unreported, "unreported in " .. path),
		unusable = if fields.unusable == nil then {} else Shape.copyStrings(fields.unusable, "unusable in " .. path),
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
