--!strict

local fs = require "@std/fs"
local Checks = require "../scenario/checks"
local Metrics = require "../scenario/metrics"
local RunRecord = require "../scenario/run-record"
local Shape = require "../core/shape"
local Reply = require "./studio-reply"
local Wire = require "./wire"

export type Checkpoint = {
	name: string,
	at: number?,
	image: Reply.Image?,
	detail: string?,
	late: boolean?,
}
export type Recording = {
	name: string,
	from: string,
	to: string,
	status: string,
	path: string?,
	seconds: number?,
	detail: string?,
}
export type Saved = {
	path: string,
	runId: string?,
	scenarioId: string?,
	commit: string?,
	tree: string?,
	viewport: string?,
	case: { [string]: string },
	checkpoints: { Checkpoint },
	recordings: { Recording },
	missingImages: { string },
	unobserved: { string },
	evidence: string?,
	run: RunRecord.Record & { read measurements: { [string]: Metrics.Summary } },
}

local function text(v: unknown): string?
	return if type(v) == "string" then v else nil
end

local function readCheckpoints(raw: unknown, path: string): { Checkpoint }
	local list: { Checkpoint } = {}
	if raw == nil then
		return list
	end
	if type(raw) ~= "table" then
		error("checkpoints in " .. path .. " must be an array", 0)
	end
	for _, item in raw do
		local row = Shape.record(item, "a checkpoint in " .. path)
		local name = text(row.name)
		if name == nil or name == "" then
			error("a checkpoint in " .. path .. " has no name", 0)
		end
		local image: Reply.Image? = nil
		if row.image ~= nil then
			local img = Shape.record(row.image, "a checkpoint image in " .. path)
			local reference = text(img.reference)
			if reference == nil then
				error("a checkpoint image in " .. path .. " has no reference", 0)
			end
			image = { reference = reference, mediaType = text(img.mediaType) or "" }
		end
		list[#list + 1] = {
			name = name,
			at = if type(row.at) == "number" then row.at else nil,
			image = image,
			detail = text(row.detail),
			late = if type(row.late) == "boolean" then row.late else nil,
		}
	end
	return list
end

local function readRecordings(raw: unknown, path: string): { Recording }
	local list: { Recording } = {}
	if raw == nil then
		return list
	end
	if type(raw) ~= "table" then
		error("recordings in " .. path .. " must be an array", 0)
	end
	for _, item in raw do
		local row = Shape.record(item, "a recording in " .. path)
		local name, from, to, status = text(row.name), text(row.from), text(row.to), text(row.status)
		if name == nil or from == nil or to == nil or status == nil then
			error("a recording in " .. path .. " is missing identity or status", 0)
		end
		list[#list + 1] = {
			name = name,
			from = from,
			to = to,
			status = status,
			path = text(row.path),
			seconds = if type(row.seconds) == "number" then row.seconds else nil,
			detail = text(row.detail),
		}
	end
	return list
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
		runId = text(fields.runId),
		scenarioId = text(fields.scenarioId),
		commit = text(fields.commit),
		tree = text(fields.tree),
		viewport = text(fields.viewport),
		case = case,
		checkpoints = readCheckpoints(fields.checkpoints, path),
		recordings = readRecordings(fields.recordings, path),
		missingImages = if fields.missingImages == nil
			then {}
			else Shape.copyStrings(fields.missingImages, "missingImages in " .. path),
		unobserved = if fields.unobserved == nil
			then {}
			else Shape.copyStrings(fields.unobserved, "unobserved in " .. path),
		evidence = text(fields.evidence),
		run = run,
	}
end

return table.freeze { read = read }
