--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Store = require "./evidence-store"
local Wire = require "./wire"

export type Judgment = { ok: boolean, fields: { [string]: unknown }?, metrics: string? }
export type Receipt = { ok: boolean, path: string, outcome: Checkpoints.Outcome }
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
	requiredImages: { string }?,
	requireClips: boolean?,
	judge: (Checkpoints.Outcome, string) -> Judgment,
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

local function report(run: Run, outcome: Checkpoints.Outcome, ok: boolean): Core.Report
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
			assert(ok, outcome.detail or "scenario or required evidence failed")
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
	return result
end

local function write(run: Run, outcome: Checkpoints.Outcome): Receipt
	local directory = run.directory
	local required = table.clone(run.settings.expected or {})
	for _, name in run.requiredImages or {} do
		table.insert(required, name)
	end
	local missing = missingImages(required, outcome.checkpoints)
	local ok = outcome.status == "done"
		and outcome.stopped
		and outcome.reset
		and run.cleanup.acknowledged
		and run.cleanup.restored
		and #missing == 0
	if run.requireClips then
		ok = ok and #outcome.clips > 0
		for _, clip in outcome.clips do
			ok = ok and clip.status == "completed" and clip.path ~= nil
		end
	end
	local judged, judgment = pcall(run.judge, outcome, directory)
	local decision: Judgment = if judged then judgment else { ok = false, fields = { judgeError = tostring(judgment) } }
	ok = ok and decision.ok == true
	if run.settings.result then
		ok = ok and outcome.result ~= nil and outcome.result ~= ""
	end
	fs.writeStringToFile(directory .. "/console.txt", outcome.console or "")
	fs.writeStringToFile(directory .. "/result.json", outcome.result or "")
	if decision.metrics then
		fs.writeStringToFile(directory .. "/metrics.md", decision.metrics .. "\n")
	end
	local viewport = run.settings.viewport
	local sealed = Store.seal(report(run, outcome, ok), {
		runId = run.runId,
		build = run.build,
		device = if viewport then viewport.name else run.device or "unspecified",
		directory = directory .. "/evidence",
	})
	local evidence = sealed.report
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
	ok = ok and evidence.passed == 1 and #sealed.issues == 0
	fs.writeStringToFile(directory .. "/evidence.json", Wire.pretty(evidence))
	local receipt: { [string]: unknown } = {
		runId = run.runId,
		scenarioId = run.scenarioId,
		studioId = run.studioId,
		commit = run.build.commit,
		tree = run.build.tree,
		viewport = if viewport then viewport.name else nil,
		elapsedSeconds = run.elapsedSeconds,
		status = outcome.status,
		detail = outcome.detail,
		checkpoints = outcome.checkpoints,
		recordings = if run.settings.clips then outcome.clips else nil,
		unobserved = outcome.missing,
		missingImages = missing,
		stopped = outcome.stopped,
		reset = outcome.reset,
		cleanup = run.cleanup,
		warnings = outcome.warnings,
		sealIssues = sealed.issues,
		evidence = directory .. "/evidence.json",
		ok = ok,
	}
	for key, value in decision.fields or {} do
		assert(
			receipt[key] == nil and key ~= "viewport" and key ~= "detail" and key ~= "recordings",
			"duplicate receipt field " .. key
		)
		receipt[key] = value
	end
	local path = directory .. "/run.json"
	fs.writeStringToFile(path, Wire.pretty(receipt))
	return { ok = ok, path = path, outcome = outcome }
end

return { write = write, missingImages = missingImages }
