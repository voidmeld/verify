--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Checks = require "../scenario/checks"
local MetricValues = require "../scenario/metric-values"
local Metrics = require "../scenario/metrics"
local Rows = require "../scenario/reported-rows"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Files = require "./files"
local Shape = require "../core/shape"
local Store = require "./evidence-store"
local Wire = require "./wire"

export type Values = { read [string]: string | number }
export type Judgment = {
	ok: boolean?,
	fields: { [string]: unknown }?,
	markdown: string?,
	metrics: string?,
	read measurements: unknown?,
	read rows: { read [number]: Checks.Reported }?,
}
export type Receipt = {
	status: string,
	ok: boolean,
	path: string,
	outcome: Checkpoints.Outcome,
	detail: string?,
	checks: { Checks.Row }?,
	unreported: { string }?,
	unusable: { string }?,
	stage: Stage?,
}
export type Run = {
	directory: string,
	runId: string,
	scenarioId: string,
	build: Core.EvidenceBuild,
	studioId: string,
	settings: Checkpoints.Options,
	cleanup: Attach.Cleanup,
	elapsedSeconds: number,
	actor: string,
	device: string?,
	case: Values?,
	requiredImages: { read [number]: string }?,
	requireClips: boolean?,
	checks: Checks.Declared?,
	judge: (Checkpoints.Outcome, string) -> Judgment,
}
export type Stage = "started" | "lock" | "attach" | "prepare" | "drive" | "receipt"
export type Identity = {
	directory: string,
	runId: string,
	scenarioId: string,
	device: string?,
	case: Values?,
	checks: Checks.Declared?,
}
export type Stopped = {
	elapsedSeconds: number,
	stage: Stage,
	detail: string,
	outcome: Checkpoints.Outcome?,
	cleanup: Attach.Cleanup?,
}
type Reasons = { all: { string }, unusable: { string } }
type Decision = {
	fields: { [string]: unknown },
	markdown: string?,
	measurements: { [string]: MetricValues.Summary }?,
	checks: { Checks.Row }?,
	unreported: { string }?,
}

local STOPPED = "faulted"
local REJECTED = "the judge rejected the run"
local FIELDS: { [string]: boolean } = {
	runId = true,
	scenarioId = true,
	studioId = true,
	commit = true,
	tree = true,
	viewport = true,
	case = true,
	elapsedSeconds = true,
	status = true,
	stage = true,
	checkpoints = true,
	recordings = true,
	observations = true,
	unobserved = true,
	missingImages = true,
	stopped = true,
	reset = true,
	cleanup = true,
	warnings = true,
	measurements = true,
	checks = true,
	unreported = true,
	unusable = true,
	sealIssues = true,
	evidence = true,
	ok = true,
	detail = true,
}

local function missingImages(
	expected: { string },
	checkpoints: { read [number]: { read name: string, read image: { read reference: string }? } }
): { string }
	local captured: { [string]: boolean } = {}
	for _, checkpoint in checkpoints do
		if checkpoint.image and checkpoint.image.reference ~= "" then
			captured[checkpoint.name] = true
		end
	end
	local missing = {}
	for _, name in expected do
		if not captured[name] then
			table.insert(missing, name)
		end
	end
	return missing
end

local function report(
	run: Run,
	outcome: Checkpoints.Outcome,
	reasons: { string },
	texts: { Core.Artifact }
): Core.Report
	local captures: { [string]: { Core.Artifact } } = {}
	local capabilities = { "capture" }
	for _, row in outcome.checkpoints do
		local artifacts: { Core.Artifact } = {}
		local image = row.image
		if image and image.reference ~= "" then
			table.insert(artifacts, {
				name = if image.mediaType == "image/png" then "frame.png" else "frame.jpg",
				mediaType = image.mediaType,
				reference = image.reference,
			})
		end
		for _, clip in outcome.clips do
			if clip.from == row.name and clip.path then
				table.insert(artifacts, { name = clip.name .. ".mp4", mediaType = "video/mp4", reference = clip.path })
				if #capabilities == 1 then
					table.insert(capabilities, "video")
				end
			end
		end
		if #artifacts > 0 then
			captures[row.name] = artifacts
		end
	end
	local result = Core.runCase({
		id = run.scenarioId,
		name = run.scenarioId,
		run = function(context)
			for _, row in outcome.checkpoints do
				if captures[row.name] then
					context:checkpoint(run.actor, row.name)
				end
			end
			assert(#reasons == 0, table.concat(reasons, "; "))
		end,
	}, {
		name = "studio",
		capabilities = capabilities,
		environment = { studioId = run.studioId },
		now = os.clock,
		invoke = function(): unknown
			error "no operations during receipt generation"
		end,
		capture = function(_, name)
			return captures[name]
		end,
	})
	local files: { Core.Artifact } = {}
	result.results[1].artifacts = files
	if outcome.result and outcome.result ~= "" then
		table.insert(
			files,
			{ name = "result.json", mediaType = "application/json", reference = run.directory .. "/result.json" }
		)
	end
	if outcome.console and outcome.console ~= "" then
		table.insert(
			files,
			{ name = "console.txt", mediaType = "text/plain", reference = run.directory .. "/console.txt" }
		)
	end
	table.move(texts, 1, #texts, #files + 1, files)
	return result
end

local function refuse(reasons: Reasons, reason: string)
	table.insert(reasons.all, reason)
	table.insert(reasons.unusable, reason)
end

local function driveReasons(run: Run, outcome: Checkpoints.Outcome, missing: { string }): Reasons
	local reasons: Reasons = { all = {}, unusable = {} }
	if outcome.status ~= "done" then
		refuse(reasons, outcome.detail or "the drive ended " .. outcome.status)
	end
	if not outcome.stopped then
		refuse(reasons, "Play did not stop")
	end
	if not outcome.reset then
		refuse(reasons, "the reset did not finish")
	end
	if not (run.cleanup.acknowledged and run.cleanup.restored) then
		refuse(reasons, "the attachment did not close cleanly: " .. (run.cleanup.detail or "no detail"))
	end
	if #missing > 0 then
		refuse(reasons, "no frame was saved for " .. table.concat(missing, ", "))
	end
	for _, row in outcome.checkpoints do
		if row.late then
			refuse(reasons, ("the hold at %s ended before the driver released it"):format(row.name))
		end
	end
	for _, observation in outcome.observations do
		if observation.status ~= "read" then
			refuse(reasons, ("observer %s: %s"):format(observation.name, observation.detail or observation.status))
		end
	end
	if run.requireClips then
		if #outcome.clips == 0 then
			refuse(reasons, "no clip was requested")
		end
		for _, clip in outcome.clips do
			if clip.status ~= "completed" or clip.path == nil then
				refuse(reasons, ("clip %s: %s"):format(clip.name, clip.detail or clip.status))
			end
		end
	end
	return reasons
end

local function saveDrive(
	directory: string,
	outcome: Checkpoints.Outcome
): ({ { [string]: unknown } }, { Core.Artifact })
	fs.writeStringToFile(directory .. "/console.txt", outcome.console or "")
	fs.writeStringToFile(directory .. "/result.json", outcome.result or "")
	local rows: { { [string]: unknown } } = {}
	local files: { Core.Artifact } = {}
	for _, observation in outcome.observations do
		local path: string? = nil
		if observation.text ~= nil then
			local name = Checkpoints.sanitize(observation.name) .. ".txt"
			local target = directory .. "/observations/" .. name
			Files.ensureDirectory(directory .. "/observations")
			fs.writeStringToFile(target, observation.text)
			table.insert(files, { name = "observation-" .. name, mediaType = "text/plain", reference = target })
			path = target
		end
		local row: { [string]: unknown } = {
			name = observation.name,
			context = observation.context,
			at = observation.at,
			status = observation.status,
			installedAt = observation.installedAt,
			readAt = observation.readAt,
			detail = observation.detail,
			path = path,
		}
		table.insert(rows, row)
	end
	return rows, files
end

local function save(directory: string, receipt: { [string]: unknown }): string
	local path = directory .. "/run.json"
	local pending = path .. ".part"
	fs.writeStringToFile(pending, Wire.pretty(receipt))
	fs.move(pending, path)
	return path
end

local function verdictOf(run: Run, judgment: Judgment, reasons: Reasons): Decision
	local ok, fields, markdown = judgment.ok, judgment.fields, judgment.markdown or judgment.metrics
	local measurements, rows = judgment.measurements, judgment.rows
	local decision: Decision = { fields = {} }
	if ok == nil and run.checks == nil then
		refuse(reasons, "the judge returned no ok and the run declares no checks")
	elseif ok ~= nil and ok ~= true then
		table.insert(reasons.all, REJECTED)
		if run.checks ~= nil then
			table.insert(reasons.unusable, REJECTED)
		end
	end
	if type(fields) == "table" then
		for key, value in fields do
			if type(key) == "string" then
				decision.fields[key] = value
			else
				refuse(reasons, ("judgment fields has the key %s, which is not text"):format(tostring(key)))
			end
		end
	elseif fields ~= nil then
		refuse(reasons, "judgment fields is not a table")
	end
	if type(markdown) == "string" then
		decision.markdown = markdown
	elseif markdown ~= nil then
		refuse(reasons, "judgment markdown is not text; give metric summaries as measurements")
	end
	if type(measurements) == "table" then
		local summaries, malformed = MetricValues.summaries(measurements)
		for _, name in malformed do
			refuse(reasons, ("measurement %s is not a metric summary"):format(name))
		end
		decision.measurements = summaries
	elseif measurements ~= nil then
		refuse(reasons, "judgment measurements is not a table")
	end
	if run.checks ~= nil then
		local verdict = Checks.judge(run.checks, measurements, rows)
		for _, failure in verdict.failures do
			table.insert(reasons.all, "check " .. failure)
		end
		for _, problem in verdict.problems do
			table.insert(reasons.unusable, "check " .. problem)
		end
		decision.checks, decision.unreported = verdict.rows, verdict.unreported
	elseif rows ~= nil then
		local reported, problems = Rows.parse(rows)
		for _, problem in problems do
			refuse(reasons, "check " .. problem)
		end
		local checks: { Checks.Row } = {}
		for _, row in reported do
			local detail = row.detail or if row.ok then "" else "failed without a detail"
			table.insert(checks, { name = row.name, ok = row.ok, detail = detail })
			if not row.ok then
				table.insert(reasons.all, ("check %s: %s"):format(row.name, detail))
			end
		end
		decision.checks = checks
	end
	return decision
end

local function judged(run: Run, outcome: Checkpoints.Outcome, reasons: Reasons): Decision
	local answered, judgment = pcall(function(): Judgment
		local returned = run.judge(outcome, run.directory)
		assert(type(returned) == "table", "the judge returned no judgment")
		return returned
	end)
	if answered then
		return verdictOf(run, judgment, reasons)
	end
	local problem = tostring(judgment)
	refuse(reasons, "the judge raised: " .. problem)
	return verdictOf(run, { ok = if run.checks ~= nil then nil else true, fields = { judgeError = problem } }, reasons)
end

local function include(receipt: { [string]: unknown }, fields: { [string]: unknown }, reasons: Reasons)
	for _, key in Shape.sortedKeys(fields) do
		local encodable, problem = pcall(Wire.encode, fields[key])
		if FIELDS[key] then
			refuse(reasons, "judge field " .. key .. " is already a receipt field")
		elseif not encodable then
			refuse(reasons, ("judge field %s cannot be written: %s"):format(key, tostring(problem)))
		else
			receipt[key] = fields[key]
		end
	end
end

local function requiredFrames(run: Run, outcome: Checkpoints.Outcome): { string }
	local names: { string } = {}
	local listed: { [string]: boolean } = {}
	local function add(name: string)
		if not listed[name] then
			listed[name] = true
			table.insert(names, name)
		end
	end
	for _, name in run.settings.expected or {} do
		add(name)
	end
	for _, name in run.requiredImages or {} do
		add(name)
	end
	for _, row in outcome.checkpoints do
		add(row.name)
	end
	return names
end

local function write(run: Run, outcome: Checkpoints.Outcome): Receipt
	local directory = run.directory
	local missing = missingImages(requiredFrames(run, outcome), outcome.checkpoints)
	local reasons = driveReasons(run, outcome, missing)
	local decision = judged(run, outcome, reasons)
	if run.settings.result and (outcome.result == nil or outcome.result == "") then
		refuse(reasons, "the scenario published no result")
	end
	local observations, texts = saveDrive(directory, outcome)
	local viewport = run.settings.viewport
	local receipt: { [string]: unknown } = {
		runId = run.runId,
		scenarioId = run.scenarioId,
		studioId = run.studioId,
		commit = run.build.commit,
		tree = run.build.tree,
		viewport = if viewport then viewport.name else nil,
		case = run.case,
		elapsedSeconds = run.elapsedSeconds,
		status = outcome.status,
		checkpoints = outcome.checkpoints,
		recordings = if run.settings.clips then outcome.clips else nil,
		observations = if run.settings.observers then observations else nil,
		unobserved = outcome.missing,
		missingImages = missing,
		stopped = outcome.stopped,
		reset = outcome.reset,
		cleanup = run.cleanup,
		warnings = outcome.warnings,
		sealIssues = {},
		evidence = directory .. "/evidence.json",
		checks = decision.checks,
		unreported = decision.unreported,
		ok = false,
	}
	local markdown = decision.markdown
	local measurements = decision.measurements
	if measurements ~= nil then
		local encodable, problem = pcall(Wire.encode, measurements)
		if encodable then
			receipt.measurements = measurements
		else
			refuse(reasons, "the measurements cannot be written: " .. tostring(problem))
		end
		markdown = markdown
			or Metrics.format { { check = run.scenarioId, lines = Metrics.report(measurements, nil).lines } }
	end
	if markdown then
		fs.writeStringToFile(directory .. "/metrics.md", markdown .. "\n")
	end
	include(receipt, decision.fields, reasons)
	local sealed = Store.seal(report(run, outcome, reasons.all, texts), {
		runId = run.runId,
		build = run.build,
		device = if viewport then viewport.name else run.device or "unspecified",
		directory = directory .. "/evidence",
	})
	local evidence = sealed.report
	for _, issue in sealed.issues do
		refuse(reasons, ("evidence %s: %s"):format(issue.subject, issue.detail))
	end
	if #sealed.issues > 0 and evidence.passed == 1 then
		evidence.passed, evidence.failed = 0, 1
		local result = evidence.results[1]
		result.status = "failed"
		for _, issue in sealed.issues do
			local failure: Core.Failure =
				{ phase = "executor", outcome = "failed", message = issue.subject .. ": " .. issue.detail }
			table.insert(result.failures, failure)
		end
	end
	if evidence.passed ~= 1 and #reasons.all == 0 then
		refuse(reasons, "the evidence report did not pass")
	end
	fs.writeStringToFile(directory .. "/evidence.json", Wire.pretty(evidence))
	local ok = #reasons.all == 0
	local detail = if ok then nil else table.concat(reasons.all, "; ")
	receipt.sealIssues, receipt.ok, receipt.detail = sealed.issues, ok, detail
	receipt.unusable = reasons.unusable
	return {
		status = outcome.status,
		ok = ok,
		path = save(directory, receipt),
		outcome = outcome,
		detail = detail,
		checks = decision.checks,
		unreported = decision.unreported,
		unusable = reasons.unusable,
	}
end

local function unfinished(
	run: Identity,
	status: string,
	stage: Stage,
	detail: string
): ({ [string]: unknown }, Checks.Verdict?)
	local verdict = if run.checks then Checks.judge(run.checks, nil, nil) else nil
	return {
		runId = run.runId,
		scenarioId = run.scenarioId,
		viewport = run.device,
		case = run.case,
		status = status,
		stage = stage,
		detail = detail,
		checks = if verdict then verdict.rows else nil,
		unreported = if verdict then verdict.unreported else nil,
		ok = false,
	},
		verdict
end

local function begin(run: Identity)
	save(run.directory, unfinished(run, "started", "started", "the run has not finished"))
end

local function stopped(run: Identity, stop: Stopped): Receipt
	local receipt, verdict = unfinished(run, STOPPED, stop.stage, stop.detail)
	receipt.elapsedSeconds = stop.elapsedSeconds
	local driven = stop.outcome
	if driven ~= nil then
		receipt.checkpoints, receipt.unobserved = driven.checkpoints, driven.missing
		receipt.recordings = driven.clips
		receipt.stopped, receipt.reset, receipt.cleanup = driven.stopped, driven.reset, stop.cleanup
		receipt.warnings = driven.warnings
		local saved, observations = pcall(saveDrive, run.directory, driven)
		receipt.observations = if saved then observations else nil
	end
	local outcome: Checkpoints.Outcome = driven
		or {
			status = "faulted",
			detail = stop.detail,
			checkpoints = {},
			missing = {},
			stopped = true,
			reset = true,
			clips = {},
			observations = {},
			warnings = {},
		}
	return {
		status = STOPPED,
		ok = false,
		path = save(run.directory, receipt),
		outcome = outcome,
		detail = stop.detail,
		checks = if verdict then verdict.rows else nil,
		unreported = if verdict then verdict.unreported else nil,
		stage = stop.stage,
	}
end

return { write = write, begin = begin, stopped = stopped, missingImages = missingImages }
