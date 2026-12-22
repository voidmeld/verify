--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Checks = require "../scenario/checks"
local Metrics = require "../scenario/metrics"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Files = require "./files"
local Shape = require "../core/shape"
local Store = require "./evidence-store"
local Wire = require "./wire"

export type Values = { [string]: string | number }
export type Judgment = {
	ok: boolean,
	fields: { [string]: unknown }?,
	metrics: string?,
	read measurements: unknown?,
	read rows: { read [number]: Checks.Reported }?,
}
export type Receipt = {
	ok: boolean,
	path: string,
	outcome: Checkpoints.Outcome,
	detail: string?,
	checks: { Checks.Row }?,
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
	requiredImages: { string }?,
	requireClips: boolean?,
	checks: Checks.Declared?,
	judge: (Checkpoints.Outcome, string) -> Judgment,
}
export type Stage = "lock" | "attach" | "prepare" | "drive" | "receipt"
export type Stopped = {
	directory: string,
	runId: string,
	scenarioId: string,
	device: string?,
	case: Values?,
	checks: Checks.Declared?,
	elapsedSeconds: number,
	stage: Stage,
	detail: string,
	outcome: Checkpoints.Outcome?,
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

local function driveReasons(run: Run, outcome: Checkpoints.Outcome, missing: { string }): { string }
	local reasons: { string } = {}
	local function refuse(reason: string)
		table.insert(reasons, reason)
	end
	if outcome.status ~= "done" then
		refuse(("the drive ended %s: %s"):format(outcome.status, outcome.detail or "no detail"))
	end
	if not outcome.stopped then
		refuse "Play did not stop"
	end
	if not outcome.reset then
		refuse "the reset did not finish"
	end
	if not (run.cleanup.acknowledged and run.cleanup.restored) then
		refuse("the attachment did not close cleanly: " .. (run.cleanup.detail or "no detail"))
	end
	if #missing > 0 then
		refuse("no frame was saved for " .. table.concat(missing, ", "))
	end
	for _, row in outcome.checkpoints do
		if row.late then
			refuse(("the hold at %s ended before the driver released it"):format(row.name))
		end
	end
	for _, observation in outcome.observations do
		if observation.status ~= "read" then
			refuse(("observer %s: %s"):format(observation.name, observation.detail or observation.status))
		end
	end
	if run.requireClips then
		if #outcome.clips == 0 then
			refuse "no clip was requested"
		end
		for _, clip in outcome.clips do
			if clip.status ~= "completed" or clip.path == nil then
				refuse(("clip %s: %s"):format(clip.name, clip.detail or clip.status))
			end
		end
	end
	return reasons
end

local function savedTexts(run: Run, outcome: Checkpoints.Outcome): ({ { [string]: unknown } }, { Core.Artifact })
	local rows: { { [string]: unknown } } = {}
	local files: { Core.Artifact } = {}
	for _, observation in outcome.observations do
		local path: string? = nil
		if observation.text ~= nil and observation.text ~= "" then
			local name = Checkpoints.sanitize(observation.name) .. ".txt"
			local target = run.directory .. "/observations/" .. name
			Files.ensureDirectory(run.directory .. "/observations")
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

local function judged(
	run: Run,
	outcome: Checkpoints.Outcome,
	reasons: { string }
): (Judgment, { Checks.Row }?, { string }?)
	local answered, judgment = pcall(function(): Judgment
		local returned = run.judge(outcome, run.directory)
		assert(type(returned) == "table", "the judge returned no judgment")
		return returned
	end)
	local decision: Judgment = { ok = false }
	if answered then
		decision = judgment
	end
	if not answered then
		local problem = tostring(judgment)
		decision.fields = { judgeError = problem }
		table.insert(reasons, "the judge raised: " .. problem)
	elseif decision.ok ~= true then
		table.insert(reasons, "the judge rejected the run")
	end
	local measured = Metrics.readings(decision.measurements)
	if type(decision.measurements) == "table" then
		for name in decision.measurements do
			if type(name) ~= "string" or measured[name] == nil then
				table.insert(reasons, ("measurement %s is not a metric summary"):format(tostring(name)))
			end
		end
	end
	if run.checks ~= nil then
		local verdict = Checks.judge(run.checks, decision.measurements, decision.rows)
		for _, failure in verdict.failures do
			table.insert(reasons, "check " .. failure)
		end
		return decision, verdict.rows, verdict.unreported
	end
	if decision.rows == nil then
		return decision, nil, nil
	end
	local rows: { Checks.Row } = {}
	for _, row in decision.rows do
		local ok = row.ok == true
		local detail = row.detail or if ok then "" else "failed without a detail"
		table.insert(rows, { name = row.name, ok = ok, detail = detail })
		if not ok then
			table.insert(reasons, ("check %s: %s"):format(row.name, detail))
		end
	end
	return decision, rows, nil
end

local function include(receipt: { [string]: unknown }, fields: { [string]: unknown }, reasons: { string })
	for _, key in Shape.sortedKeys(fields) do
		local encodable, problem = pcall(Wire.encode, fields[key])
		if receipt[key] ~= nil or key == "viewport" or key == "detail" or key == "recordings" then
			table.insert(reasons, "judge field " .. key .. " is already a receipt field")
		elseif not encodable then
			table.insert(reasons, ("judge field %s cannot be written: %s"):format(key, tostring(problem)))
		else
			receipt[key] = fields[key]
		end
	end
end

local function write(run: Run, outcome: Checkpoints.Outcome): Receipt
	local directory = run.directory
	local required = table.clone(run.settings.expected or {})
	for _, name in run.requiredImages or {} do
		table.insert(required, name)
	end
	local missing = missingImages(required, outcome.checkpoints)
	local reasons = driveReasons(run, outcome, missing)
	local decision, checks, unreported = judged(run, outcome, reasons)
	if run.settings.result and (outcome.result == nil or outcome.result == "") then
		table.insert(reasons, "the scenario published no result")
	end
	fs.writeStringToFile(directory .. "/console.txt", outcome.console or "")
	fs.writeStringToFile(directory .. "/result.json", outcome.result or "")
	local observations, texts = savedTexts(run, outcome)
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
		ok = false,
	}
	receipt.checks, receipt.unreported = checks, unreported
	local metrics = decision.metrics
	if decision.measurements ~= nil then
		local readings = Metrics.readings(decision.measurements)
		include(receipt, { measurements = readings }, reasons)
		metrics = metrics or Metrics.format { { check = run.scenarioId, lines = Metrics.report(readings, nil).lines } }
	end
	if metrics then
		fs.writeStringToFile(directory .. "/metrics.md", metrics .. "\n")
	end
	include(receipt, decision.fields or {}, reasons)
	local sealed = Store.seal(report(run, outcome, reasons, texts), {
		runId = run.runId,
		build = run.build,
		device = if viewport then viewport.name else run.device or "unspecified",
		directory = directory .. "/evidence",
	})
	local evidence = sealed.report
	for _, issue in sealed.issues do
		table.insert(reasons, ("evidence %s: %s"):format(issue.subject, issue.detail))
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
	if evidence.passed ~= 1 and #reasons == 0 then
		table.insert(reasons, "the evidence report did not pass")
	end
	fs.writeStringToFile(directory .. "/evidence.json", Wire.pretty(evidence))
	local ok = #reasons == 0
	local detail = outcome.detail or if ok then nil else table.concat(reasons, "; ")
	receipt.sealIssues, receipt.ok, receipt.detail = sealed.issues, ok, detail
	local path = directory .. "/run.json"
	fs.writeStringToFile(path, Wire.pretty(receipt))
	return { ok = ok, path = path, outcome = outcome, detail = detail, checks = checks }
end

local function stopped(run: Stopped): Receipt
	local outcome: Checkpoints.Outcome = run.outcome
		or {
			status = "faulted",
			detail = run.detail,
			checkpoints = {},
			missing = {},
			stopped = true,
			reset = true,
			clips = {},
			observations = {},
			warnings = {},
		}
	local verdict = if run.checks then Checks.judge(run.checks, nil, nil) else nil
	local path = run.directory .. "/run.json"
	fs.writeStringToFile(
		path,
		Wire.pretty {
			runId = run.runId,
			scenarioId = run.scenarioId,
			viewport = run.device,
			case = run.case,
			elapsedSeconds = run.elapsedSeconds,
			status = "faulted",
			stage = run.stage,
			detail = run.detail,
			checks = if verdict then verdict.rows else nil,
			unreported = if verdict then verdict.unreported else nil,
			ok = false,
		}
	)
	return {
		ok = false,
		path = path,
		outcome = outcome,
		detail = run.detail,
		checks = if verdict then verdict.rows else nil,
	}
end

return { write = write, stopped = stopped, missingImages = missingImages }
