--!strict

local Shape = require "../core/shape"

export type Severity = "error" | "warn"
export type Finding = { code: string, elementId: string, detail: string, severity: Severity }
export type Summary = { audited: boolean, clean: boolean, errors: number, warnings: number, findings: { Finding } }
export type Vector3 = { read x: number, read y: number, read z: number }
export type Bounds3 = {
	read minX: number,
	read minY: number,
	read minZ: number,
	read maxX: number,
	read maxY: number,
	read maxZ: number,
}
export type PartSample = {
	read id: string,
	read bounds: Bounds3,
	read attached: boolean?,
	read drawcalls: number?,
	read triangles: number?,
	read doubleSided: boolean?,
	read visible: boolean?,
}
export type Scene3DSample = {
	read parts: { PartSample },
	read floorY: number?,
	read totalDrawcalls: number?,
	read totalTriangles: number?,
	read interiorHolePixels: number?,
	read silhouettePixels: number?,
	read occludedRays: number?,
	read totalRays: number?,
	read frameHeightShare: number?,
}
export type Scene3DAuditConfig = {
	read maxFloatingStuds: number?,
	read maxSunkStuds: number?,
	read maxDrawcalls: number?,
	read maxTriangles: number?,
	read maxInteriorHoleShare: number?,
	read maxOccludedRayShare: number?,
	read minFrameHeightShare: number?,
	read maxFrameHeightShare: number?,
	read requireAttached: boolean?,
}
export type PoseFrame = {
	read timeSeconds: number,
	read rootPos: Vector3,
	read poseHash: string?,
	read footContacts: { read [string]: boolean }?,
	read footPositions: { read [string]: Vector3 }?,
	read maxJointDeltaDeg: number?,
}
export type MotionAuditConfig = {
	read maxFootSkateSpeed: number?,
	read maxRootStepDistance: number?,
	read maxJointPopDeg: number?,
	read maxStaticSeconds: number?,
	read looping: boolean?,
	read maxLoopSeamDistance: number?,
	read phaseLockedPeers: number?,
}
export type SoundSample = {
	read id: string,
	read soundGroup: string?,
	read startedAtSeconds: number?,
	read peakDb: number?,
	read durationSeconds: number?,
}
export type AudioAuditConfig = {
	read requireSoundGroup: boolean?,
	read requireAudible: boolean?,
	read maxPeakDb: number?,
	read minPeakDb: number?,
	read visualImpactSeconds: number?,
	read maxSyncLatencyMs: number?,
}
export type ReadabilitySample = {
	read subjectLuma: number,
	read backdropLuma: number,
	read crushedBlackShare: number?,
	read blownWhiteShare: number?,
	read dominantBandShare: number?,
}
export type ReadabilityAuditConfig = {
	read minContrastDelta: number?,
	read maxCrushedBlackShare: number?,
	read maxBlownWhiteShare: number?,
	read maxDominantBandShare: number?,
}
type Peak = { value: number, at: number, count: number }

local ROUNDING = 1e-9

local function exceeds(value: number, limit: number): boolean
	return value > limit + ROUNDING
end

local function optional(value: number?, label: string): number?
	return if value == nil then nil else Shape.nonnegativeNumber(value, label)
end

local function finite(value: number, label: string): number
	assert(Shape.finite(value), label .. " must be a finite number")
	return value
end

local function share(part: number?, whole: number?, label: string): number?
	local count, total = optional(part, label), optional(whole, label .. " total")
	if count == nil or total == nil then
		return nil
	elseif total > 0 then
		return count / total
	end
	return if count > 0 then 1 else 0
end

local function add(findings: { Finding }, code: string, elementId: string, detail: string)
	local finding: Finding = { code = code, elementId = elementId, detail = detail, severity = "error" }
	table.insert(findings, finding)
end

local function sort(findings: { Finding }): { Finding }
	table.sort(findings, function(a: Finding, b: Finding): boolean
		if a.elementId ~= b.elementId then
			return a.elementId < b.elementId
		end
		return if a.code ~= b.code then a.code < b.code else a.detail < b.detail
	end)
	return findings
end

local function summarize(findings: { Finding }): Summary
	local summary: Summary = { audited = true, clean = true, errors = 0, warnings = 0, findings = findings }
	for _, finding in findings do
		if finding.severity == "error" then
			summary.errors += 1
		else
			summary.warnings += 1
		end
	end
	summary.clean = summary.errors == 0
	return summary
end

local function checkedBounds(bounds: Bounds3, label: string): Bounds3
	for _, value in { bounds.minX, bounds.minY, bounds.minZ, bounds.maxX, bounds.maxY, bounds.maxZ } do
		finite(value, label)
	end
	assert(
		bounds.minX <= bounds.maxX and bounds.minY <= bounds.maxY and bounds.minZ <= bounds.maxZ,
		label .. " must not hold a minimum above its maximum"
	)
	return bounds
end

local function auditScene3D(scene: Scene3DSample, config: Scene3DAuditConfig): { Finding }
	local findings: { Finding } = {}
	local drawcalls, triangles = 0, 0
	local lowestId, lowestY = "", math.huge
	for _, part in scene.parts do
		local id = Shape.requiredString(part.id, "scene part id")
		local bounds = checkedBounds(part.bounds, id .. " bounds")
		local partDrawcalls = optional(part.drawcalls, id .. " drawcalls") or 0
		local partTriangles = optional(part.triangles, id .. " triangles") or 0
		if part.visible == false then
			continue
		end
		drawcalls += partDrawcalls
		triangles += partTriangles
		if bounds.minY < lowestY or (bounds.minY == lowestY and id < lowestId) then
			lowestId, lowestY = id, bounds.minY
		end
		if config.requireAttached == true and part.attached == false then
			add(findings, "detached_part", id, "is visible but not attached")
		end
	end

	local floorY = finite(scene.floorY or 0, "scene floorY")
	local floating = optional(config.maxFloatingStuds, "scene maxFloatingStuds")
	local sunk = optional(config.maxSunkStuds, "scene maxSunkStuds")
	if lowestY < math.huge then
		local gap = lowestY - floorY
		if floating ~= nil and exceeds(gap, floating) then
			add(
				findings,
				"floating_subject",
				lowestId,
				("is %g studs above the floor, the limit is %g"):format(gap, floating)
			)
		elseif sunk ~= nil and exceeds(-gap, sunk) then
			add(findings, "sunk_subject", lowestId, ("is %g studs below the floor, the limit is %g"):format(-gap, sunk))
		end
	end

	local function limit(code: string, value: number?, maximum: number?, unit: string)
		if value ~= nil and maximum ~= nil and exceeds(value, maximum) then
			add(findings, code, "scene", ("has %g %s, the limit is %g"):format(value, unit, maximum))
		end
	end
	limit(
		"interior_silhouette_hole",
		share(scene.interiorHolePixels, scene.silhouettePixels, "scene silhouette pixels"),
		optional(config.maxInteriorHoleShare, "scene maxInteriorHoleShare"),
		"of its silhouette open"
	)
	limit(
		"camera_occluded",
		share(scene.occludedRays, scene.totalRays, "scene camera rays"),
		optional(config.maxOccludedRayShare, "scene maxOccludedRayShare"),
		"of its camera rays blocked"
	)
	limit(
		"drawcall_budget_exceeded",
		optional(scene.totalDrawcalls, "scene totalDrawcalls") or drawcalls,
		optional(config.maxDrawcalls, "scene maxDrawcalls"),
		"drawcalls"
	)
	limit(
		"triangle_budget_exceeded",
		optional(scene.totalTriangles, "scene totalTriangles") or triangles,
		optional(config.maxTriangles, "scene maxTriangles"),
		"triangles"
	)

	local height = optional(scene.frameHeightShare, "scene frameHeightShare")
	local minimum = optional(config.minFrameHeightShare, "scene minFrameHeightShare")
	local maximum = optional(config.maxFrameHeightShare, "scene maxFrameHeightShare")
	assert(minimum == nil or maximum == nil or minimum <= maximum, "scene frame height limits must not cross")
	if height ~= nil and minimum ~= nil and exceeds(minimum, height) then
		add(
			findings,
			"frame_height_out_of_range",
			"scene",
			("fills %g of the frame height, the minimum is %g"):format(height, minimum)
		)
	elseif height ~= nil and maximum ~= nil and exceeds(height, maximum) then
		add(
			findings,
			"frame_height_out_of_range",
			"scene",
			("fills %g of the frame height, the maximum is %g"):format(height, maximum)
		)
	end
	return sort(findings)
end

local function checkedPoint(point: Vector3, label: string): Vector3
	for _, value in { point.x, point.y, point.z } do
		finite(value, label)
	end
	return point
end

local function distance(a: Vector3, b: Vector3): number
	return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

local function track(peaks: { [string]: Peak }, id: string, value: number, limit: number?, at: number)
	if limit == nil or not exceeds(value, limit) then
		return
	end
	local peak = peaks[id]
	if peak == nil then
		peaks[id] = { value = value, at = at, count = 1 }
		return
	end
	peak.count += 1
	if value > peak.value then
		peak.value, peak.at = value, at
	end
end

local function auditMotion(samples: { PoseFrame }, config: MotionAuditConfig): { Finding }
	local skateLimit = optional(config.maxFootSkateSpeed, "motion maxFootSkateSpeed")
	local stepLimit = optional(config.maxRootStepDistance, "motion maxRootStepDistance")
	local popLimit = optional(config.maxJointPopDeg, "motion maxJointPopDeg")
	local staticLimit = optional(config.maxStaticSeconds, "motion maxStaticSeconds")
	local seamLimit = optional(config.maxLoopSeamDistance, "motion maxLoopSeamDistance")
	local peers = optional(config.phaseLockedPeers, "motion phaseLockedPeers") or 0
	local findings: { Finding } = {}
	local skates: { [string]: Peak } = {}
	local steps: { [string]: Peak } = {}
	local pops: { [string]: Peak } = {}
	local previous: PoseFrame? = nil
	local heldSince, longest, longestSince = 0, 0, 0

	for index, frame in samples do
		local label = ("motion frame %d"):format(index)
		local now = finite(frame.timeSeconds, label .. " timeSeconds")
		checkedPoint(frame.rootPos, label .. " rootPos")
		local contacts, positions = frame.footContacts or {}, frame.footPositions or {}
		for foot, position in positions do
			checkedPoint(position, ("%s %s position"):format(label, foot))
		end
		track(pops, "joints", optional(frame.maxJointDeltaDeg, label .. " maxJointDeltaDeg") or 0, popLimit, now)
		if previous == nil then
			heldSince = now
		else
			local elapsed = now - previous.timeSeconds
			assert(elapsed > 0, label .. " must be later than the frame before it")
			track(steps, "root", distance(previous.rootPos, frame.rootPos), stepLimit, now)
			local oldContacts, oldPositions = previous.footContacts or {}, previous.footPositions or {}
			for foot, planted in contacts do
				local from, to = oldPositions[foot], positions[foot]
				if planted and oldContacts[foot] == true and from ~= nil and to ~= nil then
					track(skates, foot, distance(from, to) / elapsed, skateLimit, now)
				end
			end
			if frame.poseHash == nil or frame.poseHash ~= previous.poseHash then
				heldSince = now
			elseif now - heldSince > longest then
				longest, longestSince = now - heldSince, heldSince
			end
		end
		previous = frame
	end

	local function report(code: string, peaks: { [string]: Peak }, limit: number?, format: string)
		for id, peak in peaks do
			add(findings, code, id, format:format(peak.value, peak.at, limit or 0, peak.count))
		end
	end
	report("foot_skate", skates, skateLimit, "slides at %g studs/s while planted at %g s, the limit is %g (frames: %d)")
	report("root_teleport", steps, stepLimit, "jumps %g studs in one frame at %g s, the limit is %g (frames: %d)")
	report("joint_pop", pops, popLimit, "turn %g degrees in one frame at %g s, the limit is %g (frames: %d)")
	if staticLimit ~= nil and exceeds(longest, staticLimit) then
		add(
			findings,
			"pose_frozen",
			"pose",
			("does not change for %g s from %g s, the limit is %g s"):format(longest, longestSince, staticLimit)
		)
	end

	local first, last = samples[1], previous
	if config.looping == true and seamLimit ~= nil and first ~= nil and last ~= nil then
		local function seam(id: string, from: Vector3, to: Vector3)
			local gap = distance(from, to)
			if exceeds(gap, seamLimit) then
				add(
					findings,
					"loop_seam_jump",
					id,
					("jumps %g studs at the loop seam, the limit is %g"):format(gap, seamLimit)
				)
			end
		end
		seam("root", first.rootPos, last.rootPos)
		local ends = last.footPositions or {}
		for foot, position in first.footPositions or {} do
			local final = ends[foot]
			if final ~= nil then
				seam(foot, position, final)
			end
		end
	end
	if peers > 0 then
		add(findings, "phase_locked_peers", "peers", ("%g peers move in the same phase"):format(peers))
	end
	return sort(findings)
end

local function auditAudio(sounds: { SoundSample }, config: AudioAuditConfig): { Finding }
	local loudest = finite(config.maxPeakDb or -0.5, "audio maxPeakDb")
	local quietest = finite(config.minPeakDb or -60, "audio minPeakDb")
	assert(quietest <= loudest, "audio peak limits must not cross")
	local impact, latency = config.visualImpactSeconds, optional(config.maxSyncLatencyMs, "audio maxSyncLatencyMs")
	if impact ~= nil then
		finite(impact, "audio visualImpactSeconds")
	end
	local findings: { Finding } = {}
	local audible = false
	for _, sound in sounds do
		local id = Shape.requiredString(sound.id, "sound id")
		optional(sound.durationSeconds, id .. " durationSeconds")
		if config.requireSoundGroup == true and (sound.soundGroup == nil or sound.soundGroup == "") then
			add(findings, "unrouted_sound", id, "names no sound group")
		end
		local peak = sound.peakDb
		if peak ~= nil then
			assert(peak == -math.huge or Shape.finite(peak), id .. " peakDb must be a finite number or silence")
			audible = audible or not exceeds(quietest, peak)
			if exceeds(peak, loudest) then
				add(findings, "audio_clipping", id, ("peaks at %g dB, the limit is %g dB"):format(peak, loudest))
			end
		end
		local started = sound.startedAtSeconds
		if started ~= nil then
			finite(started, id .. " startedAtSeconds")
			if impact ~= nil and latency ~= nil then
				local offset = (started - impact) * 1000
				if exceeds(math.abs(offset), latency) then
					add(
						findings,
						"audio_sync_late",
						id,
						("starts %g ms %s the visual impact, the limit is %g ms"):format(
							math.abs(offset),
							if offset < 0 then "before" else "after",
							latency
						)
					)
				end
			end
		end
	end
	if config.requireAudible == true and not audible then
		add(
			findings,
			"missing_audio",
			"audio",
			if #sounds == 0 then "has no sound sample" else ("has no measured peak at or above %g dB"):format(quietest)
		)
	end
	return sort(findings)
end

local function auditReadability(sample: ReadabilitySample, config: ReadabilityAuditConfig): { Finding }
	local findings: { Finding } = {}
	local delta = math.abs(finite(sample.subjectLuma, "subjectLuma") - finite(sample.backdropLuma, "backdropLuma"))
	local minimum = optional(config.minContrastDelta, "readability minContrastDelta")
	if minimum ~= nil and exceeds(minimum, delta) then
		add(
			findings,
			"low_value_separation",
			"subject",
			("differs from its backdrop by %g luma, the minimum is %g"):format(delta, minimum)
		)
	end
	local function limit(code: string, value: number?, maximum: number?, label: string, unit: string)
		local measured, allowed = optional(value, label .. "Share"), optional(maximum, label .. "Share limit")
		if measured ~= nil and allowed ~= nil and exceeds(measured, allowed) then
			add(findings, code, "frame", ("has %g of its pixels %s, the limit is %g"):format(measured, unit, allowed))
		end
	end
	limit("crushed_blacks", sample.crushedBlackShare, config.maxCrushedBlackShare, "crushedBlack", "crushed to black")
	limit("blown_whites", sample.blownWhiteShare, config.maxBlownWhiteShare, "blownWhite", "blown to white")
	limit(
		"flat_luminance_band",
		sample.dominantBandShare,
		config.maxDominantBandShare,
		"dominantBand",
		"in one luminance band"
	)
	return sort(findings)
end

return table.freeze {
	auditAudio = auditAudio,
	auditMotion = auditMotion,
	auditReadability = auditReadability,
	auditScene3D = auditScene3D,
	sort = sort,
	summarize = summarize,
}
