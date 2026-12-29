--!strict

local Shape = require "../core/shape"
local Audits = require "./design-audits"

export type TargetKind = "still" | "clip"
export type Space = "2d" | "3d"
export type Severity = Audits.Severity
export type DesignCaptureSpec = {
	read document: string,
	read space: Space,
	read id: string,
	read kind: TargetKind,
	read view: string?,
	read sequence: string?,
	read audio: boolean?,
	read targetPath: string?,
	read note: string?,
}
export type Rect = { read x: number, read y: number, read width: number, read height: number }
export type LayoutElement = {
	read id: string,
	read kind: string?,
	read rect: Rect,
	read parentRect: Rect?,
	read interactive: boolean?,
	read textTruncated: boolean?,
	read clipped: boolean?,
	read visible: boolean?,
}
export type LayoutAuditConfig = {
	read viewport: Rect,
	read safeTop: number?,
	read safeBottom: number?,
	read minTouchPx: number?,
	read maxOverlapPx: number?,
}
export type LayoutFinding = Audits.Finding
export type AuditInput<Sample, Config> = {
	read sample: Sample?,
	read config: Config?,
	read findings: { Audits.Finding }?,
}
export type CaptureArtifact = {
	read spec: DesignCaptureSpec,
	read actualPath: string,
	read stripPath: string?,
	read audioObserved: boolean?,
	read durationSeconds: number?,
	read elements: { LayoutElement }?,
	read scene3d: AuditInput<Audits.Scene3DSample, Audits.Scene3DAuditConfig>?,
	read motion: AuditInput<{ Audits.PoseFrame }, Audits.MotionAuditConfig>?,
	read audio: AuditInput<{ Audits.SoundSample }, Audits.AudioAuditConfig>?,
	read readability: AuditInput<Audits.ReadabilitySample, Audits.ReadabilityAuditConfig>?,
}
export type PacketOptions = {
	read layout: LayoutAuditConfig?,
	read layouts: { read [string]: LayoutAuditConfig }?,
}
export type Problem = { code: string, detail: string }
export type LayoutSummary = Audits.Summary
export type Entry = {
	document: string,
	space: Space,
	id: string,
	kind: TargetKind,
	view: string?,
	sequence: string?,
	actual: { path: string, stripPath: string?, durationSeconds: number?, audioObserved: boolean? },
	target: { kind: TargetKind, path: string, audio: boolean?, note: string? }?,
	layout: LayoutSummary,
	scene3d: Audits.Summary?,
	motion: Audits.Summary?,
	audio: Audits.Summary?,
	readability: Audits.Summary?,
	problems: { Problem },
}
export type Manifest = { schema: string, runId: string, commit: string, ok: boolean, entries: { Entry } }
export type Packet = { manifest: Manifest, markdown: string }

local SCHEMA = "verify.design-packet.v1"
local SPACES: { [string]: Space } = { ["2d"] = "2d", ["3d"] = "3d" }
local KINDS: { [string]: TargetKind } = { still = "still", clip = "clip" }

local function checkedRect(rect: Rect, label: string): Rect
	for _, value in { rect.x, rect.y, rect.width, rect.height } do
		assert(Shape.finite(value), label .. " must hold finite numbers")
	end
	return rect
end

local function overlap(a: Rect, b: Rect): (number, number)
	return math.min(a.x + a.width, b.x + b.width) - math.max(a.x, b.x),
		math.min(a.y + a.height, b.y + b.height) - math.max(a.y, b.y)
end

local function overflow(inner: Rect, outer: Rect): number
	return math.max(
		outer.x - inner.x,
		outer.y - inner.y,
		inner.x + inner.width - outer.x - outer.width,
		inner.y + inner.height - outer.y - outer.height
	)
end

local function siblings(a: LayoutElement, b: LayoutElement): boolean
	local left, right = a.parentRect, b.parentRect
	if left == nil or right == nil then
		return left == right
	end
	return left.x == right.x and left.y == right.y and left.width == right.width and left.height == right.height
end

local function auditLayout(elements: { LayoutElement }, config: LayoutAuditConfig): { LayoutFinding }
	local viewport = checkedRect(config.viewport, "layout viewport")
	assert(viewport.width > 0 and viewport.height > 0, "layout viewport must have a positive size")
	local safeTop = Shape.nonnegativeNumber(config.safeTop or 0, "layout safeTop")
	local safeBottom = Shape.nonnegativeNumber(config.safeBottom or 0, "layout safeBottom")
	local touch = Shape.nonnegativeNumber(config.minTouchPx or 48, "layout minTouchPx")
	local slack = Shape.nonnegativeNumber(config.maxOverlapPx or 1, "layout maxOverlapPx")
	local bands: { { name: string, rect: Rect } } = {
		{ name = "top", rect = { x = viewport.x, y = viewport.y, width = viewport.width, height = safeTop } },
		{
			name = "bottom",
			rect = {
				x = viewport.x,
				y = viewport.y + viewport.height - safeBottom,
				width = viewport.width,
				height = safeBottom,
			},
		},
	}
	local findings: { LayoutFinding } = {}
	local function find(code: string, elementId: string, detail: string, severity: Severity?)
		local finding: LayoutFinding =
			{ code = code, elementId = elementId, detail = detail, severity = severity or "error" }
		table.insert(findings, finding)
	end
	local controls: { LayoutElement } = {}
	for _, element in elements do
		local id = Shape.requiredString(element.id, "layout element id")
		local rect = checkedRect(element.rect, id .. " rect")
		local parent = element.parentRect
		if parent ~= nil then
			checkedRect(parent, id .. " parentRect")
		end
		if element.visible == false then
			continue
		end
		local size = ("%gx%g px"):format(rect.width, rect.height)
		local past = overflow(rect, viewport)
		if past > slack then
			find("clipped", id, ("extends %g px outside the viewport"):format(past))
		end
		past = if parent ~= nil then overflow(rect, parent) else 0
		if past > slack then
			find("clipped", id, ("extends %g px outside its parent"):format(past))
		end
		if element.clipped == true then
			find("clipped", id, "was reported as clipped")
		end
		if element.textTruncated == true then
			find("text_truncated", id, "does not show its whole text")
		end
		if rect.width <= 0 or rect.height <= 0 then
			find("collapsed_bounds", id, "is visible at " .. size)
		end
		for _, band in bands do
			local width, height = overlap(rect, band.rect)
			if width > 0 and height > 0 then
				find(
					"safe_area_overlap",
					id,
					("covers %g px of the %s safe area"):format(height, band.name),
					if element.interactive == true then "error" else "warn"
				)
			end
		end
		if element.interactive == true then
			if rect.width < touch or rect.height < touch then
				find("touch_target_small", id, ("is %s, the minimum is %g px"):format(size, touch))
			end
			for _, other in controls do
				local width, height = overlap(rect, other.rect)
				if width > slack and height > slack and siblings(element, other) then
					local first, second = other.id, id
					if second < first then
						first, second = second, first
					end
					find("sibling_overlap", first, ("overlaps %s by %gx%g px"):format(second, width, height))
				end
			end
			table.insert(controls, element)
		end
	end
	return Audits.sort(findings)
end

local function unaudited(): Audits.Summary
	return { audited = false, clean = false, errors = 0, warnings = 0, findings = {} }
end

local function summarize(artifact: CaptureArtifact, options: PacketOptions, problems: { Problem }): LayoutSummary
	local view, layouts = artifact.spec.view, options.layouts
	local own = if view ~= nil and layouts ~= nil then layouts[view] else nil
	local config = own or options.layout
	local summary = unaudited()
	if artifact.elements == nil then
		return summary
	elseif config == nil then
		table.insert(problems, { code = "layout_unconfigured", detail = "has elements but no layout config" })
		return summary
	end
	return Audits.summarize(auditLayout(artifact.elements, config))
end

local function inspect<Sample, Config>(
	domain: string,
	input: AuditInput<Sample, Config>?,
	audit: (Sample, Config) -> { Audits.Finding },
	problems: { Problem }
): Audits.Summary?
	if input == nil then
		return nil
	end
	local sample, config = input.sample, input.config
	local findings: { Audits.Finding } = if input.findings ~= nil then table.clone(input.findings) else {}
	if sample ~= nil and config ~= nil then
		local found = audit(sample, config)
		table.move(found, 1, #found, #findings + 1, findings)
	elseif sample ~= nil or config ~= nil or input.findings == nil then
		table.insert(problems, {
			code = domain .. "_unconfigured",
			detail = ("needs both a %s sample and its config, or finished findings"):format(domain),
		})
		if input.findings == nil then
			return unaudited()
		end
	end
	return Audits.summarize(Audits.sort(findings))
end

local function domains(entry: Entry): { { name: string, summary: Audits.Summary } }
	local out: { { name: string, summary: Audits.Summary } } = {}
	local function include(name: string, summary: Audits.Summary?)
		if summary ~= nil then
			table.insert(out, { name = name, summary = summary })
		end
	end
	include("scene3d", entry.scene3d)
	include("motion", entry.motion)
	include("audio", entry.audio)
	include("readability", entry.readability)
	return out
end

local function bind(artifact: CaptureArtifact, options: PacketOptions): Entry
	local spec = artifact.spec
	local problems: { Problem } = {}
	local function problem(code: string, detail: string)
		table.insert(problems, { code = code, detail = detail })
	end
	local kind = Shape.enumValue(spec.kind, KINDS, "design spec", "kind", "target kind")
	if string.find(artifact.actualPath, "%S") == nil then
		problem("actual_missing", "names no captured file")
	end
	if spec.audio == true and kind == "still" then
		problem("audio_on_still", "a still cannot carry audio")
	elseif spec.audio == true and artifact.audioObserved ~= true then
		problem("audio_missing", "the clip requires audio, but none was observed")
	end
	local duration = artifact.durationSeconds
	if duration ~= nil and not (Shape.finite(duration) and duration > 0) then
		problem("duration_invalid", ("runs %s seconds"):format(tostring(duration)))
		duration = nil
	end
	local motion = artifact.motion
	if motion ~= nil and motion.sample ~= nil and #motion.sample == 0 then
		problem("motion_empty", "has a motion sample without frames")
	end
	local target = spec.targetPath
	if target ~= nil and string.find(target, "%S") == nil then
		problem("target_missing", "names an empty target path")
		target = nil
	end
	return {
		document = Shape.requiredString(spec.document, "design spec.document"),
		space = Shape.enumValue(spec.space, SPACES, "design spec", "space", "space"),
		id = Shape.requiredString(spec.id, "design spec.id"),
		kind = kind,
		view = spec.view,
		sequence = spec.sequence,
		actual = {
			path = artifact.actualPath,
			stripPath = artifact.stripPath,
			durationSeconds = duration,
			audioObserved = artifact.audioObserved,
		},
		target = if target ~= nil then { kind = kind, path = target, audio = spec.audio, note = spec.note } else nil,
		layout = summarize(artifact, options, problems),
		scene3d = inspect("scene3d", artifact.scene3d, Audits.auditScene3D, problems),
		motion = inspect("motion", motion, Audits.auditMotion, problems),
		audio = inspect("audio", artifact.audio, Audits.auditAudio, problems),
		readability = inspect("readability", artifact.readability, Audits.auditReadability, problems),
		problems = problems,
	}
end

local function text(value: string?): string
	return if value == nil or value == "" then "-" else (string.gsub(string.gsub(value, "%s+", " "), "|", "\\|"))
end

local function auditCell(layout: Audits.Summary): string
	if not layout.audited then
		return "not audited"
	elseif #layout.findings == 0 then
		return "clean"
	end
	local codes: { string } = {}
	for index, finding in layout.findings do
		codes[index] = ("%s %s"):format(finding.code, finding.elementId)
	end
	return ("%d errors, %d warnings: %s"):format(layout.errors, layout.warnings, table.concat(codes, "; "))
end

local function domainCell(entry: Entry): string
	local cells: { string } = {}
	for index, domain in domains(entry) do
		cells[index] = ("%s: %s"):format(domain.name, auditCell(domain.summary))
	end
	return text(table.concat(cells, "; "))
end

local function render(manifest: Manifest): string
	local wide = false
	for _, entry in manifest.entries do
		wide = wide or #domains(entry) > 0
	end
	local lines = {
		"# Design comparison",
		"",
		("Run %s, commit %s: %s."):format(
			text(manifest.runId),
			text(manifest.commit),
			if manifest.ok then "ready for review" else "refused"
		),
		"",
		"Compare each actual with its target. Step through clips in order and listen when the target has audio.",
		"",
		"| Document | Id | View | Kind | Actual | Target | Strip | Layout |" .. (if wide then " Audits |" else ""),
		"| --- | --- | --- | --- | --- | --- | --- | --- |" .. (if wide then " --- |" else ""),
	}
	local details: { string } = {}
	local function describe(name: string, summary: Audits.Summary)
		for _, finding in summary.findings do
			table.insert(
				details,
				("- %s [%s] %s: %s %s"):format(
					name,
					finding.code,
					finding.severity,
					text(finding.elementId),
					text(finding.detail)
				)
			)
		end
	end
	for _, entry in manifest.entries do
		local target = entry.target
		table.insert(lines, "| " .. table.concat({
			text(entry.document),
			text(entry.id),
			text(entry.view),
			if entry.kind == "clip" and target ~= nil and target.audio == true then "clip + audio" else entry.kind,
			text(entry.actual.path),
			text(if target ~= nil then target.path else nil),
			text(entry.actual.stripPath),
			text(auditCell(entry.layout)),
		}, " | ") .. " |" .. (if wide then (" %s |"):format(domainCell(entry)) else ""))
		local name = ("%s/%s (%s)"):format(text(entry.document), text(entry.id), text(entry.view))
		for _, problem in entry.problems do
			table.insert(details, ("- %s [%s] %s"):format(name, problem.code, text(problem.detail)))
		end
		describe(name, entry.layout)
		for _, domain in domains(entry) do
			describe(name, domain.summary)
		end
		if target ~= nil and target.note ~= nil then
			table.insert(details, ("- %s note: %s"):format(name, text(target.note)))
		end
	end
	if #details > 0 then
		table.move({ "", "## Details", "" }, 1, 3, #lines + 1, lines)
		table.move(details, 1, #details, #lines + 1, lines)
	end
	return table.concat(lines, "\n") .. "\n"
end

local function buildPacket(
	runId: string,
	commit: string,
	artifacts: { CaptureArtifact },
	options: PacketOptions?
): Packet
	assert(#artifacts > 0, "a design packet needs at least one artifact")
	local manifest: Manifest = {
		schema = SCHEMA,
		runId = Shape.requiredString(runId, "design packet runId"),
		commit = Shape.requiredString(commit, "design packet commit"),
		ok = true,
		entries = {},
	}
	local seen: { [string]: boolean } = {}
	for index, artifact in artifacts do
		local entry = bind(artifact, options or {})
		local key = table.concat(
			{ entry.document, entry.space, entry.id, entry.kind, entry.view or "", entry.sequence or "" },
			"\0"
		)
		if seen[key] then
			table.insert(entry.problems, { code = "duplicate_capture", detail = "was already captured in this packet" })
		end
		seen[key] = true
		manifest.entries[index] = entry
		manifest.ok = manifest.ok and #entry.problems == 0 and entry.layout.errors == 0
		for _, domain in domains(entry) do
			manifest.ok = manifest.ok and domain.summary.errors == 0
		end
	end
	return { manifest = manifest, markdown = render(manifest) }
end

return table.freeze {
	SCHEMA = SCHEMA,
	auditAudio = Audits.auditAudio,
	auditLayout = auditLayout,
	auditMotion = Audits.auditMotion,
	auditReadability = Audits.auditReadability,
	auditScene3D = Audits.auditScene3D,
	buildPacket = buildPacket,
}
