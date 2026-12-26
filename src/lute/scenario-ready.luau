--!strict

local fs = require "@std/fs"
local Image = require "../codec/image"
local Shape = require "../core/shape"
local Checks = require "../scenario/checks"
local Metrics = require "../scenario/metrics"
local RunRecord = require "../scenario/run-record"
local SavedRun = require "./saved-run"

export type Size = { read width: number, read height: number }
export type Contract = {
	read expectedCommit: string?,
	read expectedTree: string?,
	read expectedScenarioId: string?,
	read requiredViewports: { read [number]: string }?,
	read viewportSizes: { read [string]: Size }?,
	read requiredCheckpoints: { read [number]: string }?,
	read requiredClips: { read [number]: string }?,
	read minClipSeconds: number?,
	read requiredChecks: { read [number]: string }?,
	read limits: { read [string]: Metrics.Limit }?,
	read requireEvidence: boolean?,
	read requireOk: boolean?,
}
export type Finding = {
	code: string,
	viewport: string?,
	subject: string?,
	detail: string,
}
export type Result = {
	ready: boolean,
	findings: { Finding },
	runs: { SavedRun.Saved },
}

local function add(findings: { Finding }, code: string, viewport: string?, subject: string?, detail: string)
	findings[#findings + 1] = { code = code, viewport = viewport, subject = subject, detail = detail }
end

local function checkPositiveWhole(value: number, label: string)
	assert(value >= 1 and value < math.huge and value % 1 == 0, label .. " must be a positive whole number")
end

local function nonemptyFile(path: string): boolean
	local ok, meta = pcall(fs.metadata, path)
	return ok and meta.type == "file" and meta.size > 0
end

local function inspectRun(saved: SavedRun.Saved, contract: Contract, findings: { Finding })
	local vp = saved.viewport
	if contract.requireOk ~= false and saved.run.ok ~= true then
		add(findings, "run-failed", vp, saved.path, saved.run.detail or "run did not pass")
	end
	if contract.expectedScenarioId ~= nil and saved.scenarioId ~= contract.expectedScenarioId then
		add(
			findings,
			"scenario-mismatch",
			vp,
			saved.path,
			("got %s, expected %s"):format(tostring(saved.scenarioId), contract.expectedScenarioId)
		)
	end
	if contract.expectedCommit ~= nil and saved.commit ~= contract.expectedCommit then
		add(
			findings,
			"commit-mismatch",
			vp,
			saved.path,
			("got %s, expected %s"):format(tostring(saved.commit), contract.expectedCommit)
		)
	end
	if contract.expectedTree ~= nil and saved.tree ~= contract.expectedTree then
		add(
			findings,
			"tree-mismatch",
			vp,
			saved.path,
			("got %s, expected %s"):format(tostring(saved.tree), contract.expectedTree)
		)
	end
	for _, name in saved.missingImages do
		add(findings, "missing-image", vp, name, "receipt reports missing image")
	end
	for _, name in saved.unobserved do
		add(findings, "unobserved", vp, name, "receipt reports unobserved checkpoint")
	end

	local expectedSize: Size? = if contract.viewportSizes ~= nil and vp ~= nil then contract.viewportSizes[vp] else nil
	local checkpointsByName: { [string]: SavedRun.Checkpoint } = {}
	for _, cp in saved.checkpoints do
		checkpointsByName[cp.name] = cp
		if cp.late == true then
			add(findings, "late-checkpoint", vp, cp.name, "checkpoint hold ended before release")
		end
		local image = cp.image
		if image ~= nil and image.reference ~= "" then
			local ok, bytes = pcall(fs.readFileToString, image.reference)
			if not ok then
				add(findings, "missing-file", vp, cp.name, "image unreadable: " .. image.reference)
			elseif Image.mediaType(bytes) == nil then
				add(findings, "invalid-image", vp, cp.name, "file is not a recognized image: " .. image.reference)
			elseif expectedSize ~= nil then
				local width, height = Image.size(bytes)
				if width ~= expectedSize.width or height ~= expectedSize.height then
					add(
						findings,
						"viewport-size",
						vp,
						cp.name,
						("got %sx%s, expected %dx%d (%s)"):format(
							tostring(width),
							tostring(height),
							expectedSize.width,
							expectedSize.height,
							image.reference
						)
					)
				end
			end
		end
	end
	for _, name in contract.requiredCheckpoints or {} do
		local cp = checkpointsByName[name]
		if cp == nil or cp.image == nil or cp.image.reference == "" then
			add(findings, "missing-checkpoint", vp, name, "required checkpoint image was not recorded")
		end
	end

	local clipsByName: { [string]: SavedRun.Recording } = {}
	for _, rec in saved.recordings do
		clipsByName[rec.name] = rec
	end
	for _, name in contract.requiredClips or {} do
		local rec = clipsByName[name]
		if rec == nil then
			add(findings, "missing-clip", vp, name, "required clip was not recorded")
		elseif rec.status ~= "completed" then
			add(findings, "clip-incomplete", vp, name, "clip status is " .. rec.status)
		elseif rec.path == nil or rec.path == "" then
			add(findings, "missing-file", vp, name, "clip has no file path")
		elseif not nonemptyFile(rec.path) then
			add(findings, "missing-file", vp, name, "clip file missing or empty: " .. rec.path)
		elseif contract.minClipSeconds ~= nil and (rec.seconds == nil or rec.seconds < contract.minClipSeconds) then
			add(
				findings,
				"clip-short",
				vp,
				name,
				("clip duration %s s below %.2f s floor"):format(tostring(rec.seconds), contract.minClipSeconds)
			)
		end
	end

	local checksByName: { [string]: Checks.Row } = {}
	for _, row in saved.run.checks or {} do
		checksByName[row.name] = row
	end
	for _, name in contract.requiredChecks or {} do
		local row = checksByName[name]
		if row == nil then
			add(findings, "missing-check", vp, name, "required check was not recorded")
		elseif not row.ok then
			add(findings, "failed-check", vp, name, if row.detail ~= "" then row.detail else "check failed")
		end
	end

	if contract.limits ~= nil then
		local judged = Metrics.report(saved.run.measurements, contract.limits)
		for _, failure in judged.failures do
			add(findings, "metric-limit", vp, saved.scenarioId, failure)
		end
	end

	if contract.requireEvidence == true then
		local evidence = saved.evidence
		if evidence == nil or evidence == "" then
			add(findings, "missing-evidence", vp, saved.path, "receipt has no evidence report path")
		elseif not nonemptyFile(evidence) then
			add(findings, "missing-evidence", vp, evidence, "evidence report missing or empty")
		end
	end
end

local function check(inputs: { read [number]: string | SavedRun.Saved }, contract: Contract): Result
	if contract.minClipSeconds ~= nil then
		assert(
			Shape.finiteNonnegative(contract.minClipSeconds) and contract.minClipSeconds > 0,
			"minClipSeconds must be a positive finite number"
		)
	end
	if contract.viewportSizes ~= nil then
		for name, size in contract.viewportSizes do
			checkPositiveWhole(size.width, "viewportSizes[" .. name .. "].width")
			checkPositiveWhole(size.height, "viewportSizes[" .. name .. "].height")
		end
	end

	local findings: { Finding } = {}
	local runs: { SavedRun.Saved } = {}
	local seenViewports: { [string]: boolean } = {}

	if #inputs == 0 then
		add(findings, "no-runs", nil, nil, "no scenario runs were provided")
	end

	for _, entry in inputs do
		local saved: SavedRun.Saved? = nil
		if type(entry) == "string" then
			local ok, parsed = pcall(SavedRun.read, entry)
			if ok then
				saved = parsed
			else
				add(findings, "unusable-run", nil, entry, tostring(parsed))
			end
		else
			local refusal = RunRecord.refusal(entry.run)
			if refusal ~= nil then
				add(findings, "unusable-run", entry.viewport, entry.path, refusal)
			else
				saved = entry
			end
		end
		if saved ~= nil then
			runs[#runs + 1] = saved
			if saved.viewport ~= nil then
				seenViewports[saved.viewport] = true
			end
			inspectRun(saved, contract, findings)
		end
	end

	for _, vp in contract.requiredViewports or {} do
		if not seenViewports[vp] then
			add(findings, "missing-viewport", vp, nil, "no usable run recorded for viewport " .. vp)
		end
	end

	table.sort(findings, function(left: Finding, right: Finding): boolean
		if left.code ~= right.code then
			return left.code < right.code
		end
		local lvp, rvp = left.viewport or "", right.viewport or ""
		if lvp ~= rvp then
			return lvp < rvp
		end
		local ls, rs = left.subject or "", right.subject or ""
		if ls ~= rs then
			return ls < rs
		end
		return left.detail < right.detail
	end)

	return { ready = #findings == 0, findings = findings, runs = runs }
end

local function explain(result: Result): string
	if result.ready then
		return ("scenario-ready: ready (%d run(s))"):format(#result.runs)
	end
	local lines: { string } = { ("scenario-ready: blocked (%d finding(s))"):format(#result.findings) }
	for _, finding in result.findings do
		local scope = ""
		if finding.viewport ~= nil and finding.subject ~= nil then
			scope = finding.viewport .. " / " .. finding.subject .. ": "
		elseif finding.viewport ~= nil then
			scope = finding.viewport .. ": "
		elseif finding.subject ~= nil then
			scope = finding.subject .. ": "
		end
		lines[#lines + 1] = ("  [%s] %s%s"):format(finding.code, scope, finding.detail)
	end
	return table.concat(lines, "\n")
end

return table.freeze { check = check, explain = explain }
