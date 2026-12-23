--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Files = require "./files"
local Wire = require "./wire"

export type Requirement = { caseId: string, actor: string?, checkpoint: string?, mediaType: string }
export type Result = { report: Core.Report, issues: { string }, reportPath: string }
type Captured = { caseId: string, actor: string?, checkpoint: string?, mediaType: string? }

local function write(report: Core.Report, directory: string, required: { Requirement }?): Result
	assert(directory ~= "", "evidence directory must not be empty")
	local requirements: { Requirement } = required or {}
	for _, req in requirements do
		assert(req.caseId ~= "" and req.mediaType ~= "", "evidence requirements need a case and media type")
		assert(req.actor == nil or req.actor ~= "", "evidence actor must not be empty")
		assert(req.checkpoint == nil or req.checkpoint ~= "", "evidence checkpoint must not be empty")
	end
	local copy, destination = Core.decode(report), Files.absolute(directory)
	Files.ensureDirectory(destination)
	local artifactsDirectory: string?, captured: { Captured }, count = nil, {}, 0
	local summary = { Core.format(copy), "", "Artifacts:" }
	local function persist(artifact: Core.Artifact, caseId: string, actor: string?, checkpoint: string?): Core.Artifact
		count += 1
		local identity = caseId
			.. (if actor then " / " .. actor else "")
			.. (if checkpoint then " / " .. checkpoint else "")
			.. " / "
			.. artifact.name
		local saved = artifact.reference
		local ok, reason = pcall(function()
			local source, bytes = Files.absolute(artifact.reference), Files.readArtifact(artifact.reference)
			artifactsDirectory = artifactsDirectory or Files.claimDirectory(destination .. "/artifacts")
			local safe = string.sub((string.gsub(artifact.name, "[^%w._-]", "_")), 1, 60)
			local output = ("%s/%04d-%s%s"):format(
				assert(artifactsDirectory),
				count,
				safe,
				string.match(source, "(%.[%w]+)$") or ""
			)
			Files.writeArtifact(output, bytes)
			saved = output
		end)
		if ok then
			captured[#captured + 1] =
				{ caseId = caseId, actor = actor, checkpoint = checkpoint, mediaType = artifact.mediaType }
			summary[#summary + 1] = "saved " .. identity .. ": " .. saved
			return {
				name = artifact.name,
				reference = saved,
				mediaType = artifact.mediaType,
				sha256 = artifact.sha256,
				size = artifact.size,
				provenance = artifact.provenance,
				content = artifact.content,
			}
		end
		summary[#summary + 1] = "MISSING " .. identity .. ": " .. artifact.reference .. " (" .. tostring(reason) .. ")"
		return artifact
	end
	for _, result in copy.results do
		for i, artifact in result.artifacts do
			result.artifacts[i] = persist(artifact, result.id, nil, nil)
		end
		if result.evidence then
			for _, cp in result.evidence.checkpoints do
				for i, artifact in cp.artifacts do
					cp.artifacts[i] = persist(artifact, result.id, cp.actor, cp.name)
				end
			end
		end
	end
	if count == 0 then
		summary[#summary + 1] = "none"
	end
	local issues: { string } = {}
	for _, req in requirements do
		local found = false
		for _, item in captured do
			if
				item.caseId == req.caseId
				and item.mediaType == req.mediaType
				and (req.actor == nil or item.actor == req.actor)
				and (req.checkpoint == nil or item.checkpoint == req.checkpoint)
			then
				found = true
				break
			end
		end
		if not found then
			local issue = ("required durable evidence missing: %s / %s / %s / %s"):format(
				req.caseId,
				req.actor or "any actor",
				req.checkpoint or "any checkpoint",
				req.mediaType
			)
			issues[#issues + 1] = issue
			summary[#summary + 1] = "MISSING " .. issue
		end
	end
	local reportPath = destination .. "/report.json"
	fs.writeStringToFile(reportPath, Wire.encode(copy))
	fs.writeStringToFile(destination .. "/summary.txt", table.concat(summary, "\n") .. "\n")
	return { report = copy, issues = issues, reportPath = reportPath }
end

local function finish(report: Core.Report, directory: string): string
	local destination = Files.absolute(directory)
	local summaryPath, reportPath = destination .. "/summary.txt", destination .. "/report.json"
	local previous = fs.readFileToString(summaryPath)
	local index =
		assert(string.find(previous, "\nArtifacts:", 1, true), "evidence summary is missing its artifact section")
	fs.writeStringToFile(reportPath, Wire.encode(report))
	fs.writeStringToFile(summaryPath, Core.format(report) .. "\n" .. string.sub(previous, index))
	return reportPath
end

return { write = write, finish = finish }
