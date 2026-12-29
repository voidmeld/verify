--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Evidence = require "../src/evidence"
local Lute = require "../src/lute"

local Design = Evidence.design

local function codes(findings: { Evidence.DesignFinding }): { string }
	local out: { string } = {}
	for index, finding in findings do
		expect(finding.severity):toBe "error"
		out[index] = ("%s %s"):format(finding.elementId, finding.code)
	end
	return out
end

local function part(
	id: string,
	minY: number,
	maxY: number,
	attached: boolean?,
	visible: boolean?
): Evidence.DesignPartSample
	return {
		id = id,
		bounds = { minX = 0, minY = minY, minZ = 0, maxX = 1, maxY = maxY, maxZ = 1 },
		attached = attached,
		visible = visible,
		drawcalls = 2,
		triangles = 100,
	}
end

local function frame(
	at: number,
	x: number,
	foot: number?,
	planted: boolean?,
	pose: string?,
	joint: number?
): Evidence.DesignPoseFrame
	return {
		timeSeconds = at,
		rootPos = { x = x, y = 0, z = 0 },
		poseHash = pose,
		footContacts = if planted ~= nil then { left = planted } else nil,
		footPositions = if foot ~= nil then { left = { x = foot, y = 0, z = 0 } } else nil,
		maxJointDeltaDeg = joint,
	}
end

local function capture(id: string): Evidence.DesignCaptureSpec
	return { document = "subject.md", space = "3d", id = id, kind = "still" }
end

local function problems(entry: Evidence.DesignEntry): { string }
	local out: { string } = {}
	for index, problem in entry.problems do
		out[index] = problem.code
	end
	return out
end

describe("design scene audit", function()
	it("applies no limit that the config leaves out", function()
		expect(Design.auditScene3D({
			parts = { part("body", 90, 91, false) },
			interiorHolePixels = 5,
			silhouettePixels = 10,
			occludedRays = 5,
			totalRays = 10,
			frameHeightShare = 0,
		}, {})):toEqual {}
	end)

	it("reports visible detached parts only on request", function()
		local scene: Evidence.DesignScene3DSample = {
			parts = { part("a", 0, 1, false), part("b", 0, 1, false, false), part("c", 0, 1), part("d", 0, 1, true) },
		}
		expect(codes(Design.auditScene3D(scene, { requireAttached = true }))):toEqual { "a detached_part" }
		expect(Design.auditScene3D(scene, { requireAttached = false })):toEqual {}
	end)

	it("measures the lowest visible part against the floor", function()
		local config: Evidence.DesignScene3DConfig = { maxFloatingStuds = 0.2, maxSunkStuds = 0.1 }
		local function at(minY: number): { string }
			return codes(Design.auditScene3D({
				parts = { part("head", 20, 21), part("foot", minY, 20), part("hidden", -50, 0, nil, false) },
				floorY = 10,
			}, config))
		end
		expect(at(10.2)):toEqual {}
		expect(at(9.9)):toEqual {}
		expect(at(10.3)):toEqual { "foot floating_subject" }
		expect(at(9.8)):toEqual { "foot sunk_subject" }
		expect(Design.auditScene3D({ parts = {} }, config)):toEqual {}
	end)

	it("reports open silhouettes and blocked cameras past their share", function()
		local config: Evidence.DesignScene3DConfig = { maxInteriorHoleShare = 0.29, maxOccludedRayShare = 0.5 }
		local function at(holes: number, silhouette: number, blocked: number, rays: number): { string }
			return codes(Design.auditScene3D({
				parts = {},
				interiorHolePixels = holes,
				silhouettePixels = silhouette,
				occludedRays = blocked,
				totalRays = rays,
			}, config))
		end
		expect(at(29, 100, 5, 10)):toEqual {}
		expect(at(0, 0, 0, 0)):toEqual {}
		expect(at(30, 100, 6, 10)):toEqual { "scene camera_occluded", "scene interior_silhouette_hole" }
		expect(at(1, 0, 0, 0)):toEqual { "scene interior_silhouette_hole" }
	end)

	it("reports a subject that fills too little or too much of the frame", function()
		local config: Evidence.DesignScene3DConfig = { minFrameHeightShare = 0.4, maxFrameHeightShare = 0.8 }
		for value, count in { [0.39] = 1, [0.4] = 0, [0.8] = 0, [0.81] = 1 } do
			local found = codes(Design.auditScene3D({ parts = {}, frameHeightShare = value }, config))
			expect(found):toEqual(if count == 1 then { "scene frame_height_out_of_range" } else {})
		end
	end)

	it("budgets the stated totals, or else the sum of visible parts", function()
		local parts = { part("a", 0, 1), part("b", 0, 1), part("c", 0, 1, nil, false) }
		local both = { "scene drawcall_budget_exceeded", "scene triangle_budget_exceeded" }
		expect(Design.auditScene3D({ parts = parts }, { maxDrawcalls = 4, maxTriangles = 200 })):toEqual {}
		expect(codes(Design.auditScene3D({ parts = parts }, { maxDrawcalls = 3, maxTriangles = 199 }))):toEqual(both)
		local stated: Evidence.DesignScene3DSample = { parts = parts, totalDrawcalls = 9, totalTriangles = 900 }
		expect(codes(Design.auditScene3D(stated, { maxDrawcalls = 8, maxTriangles = 899 }))):toEqual(both)
	end)

	it("raises on bounds and limits that no comparison could judge", function()
		Brief.throws("finite", function()
			Design.auditScene3D({ parts = { part("a", math.nan, 1) } }, {})
		end)
		Brief.throws("minimum above its maximum", function()
			Design.auditScene3D({ parts = { part("a", 2, 1) } }, {})
		end)
		Brief.throws("maxDrawcalls", function()
			Design.auditScene3D({ parts = {} }, { maxDrawcalls = -1 })
		end)
		Brief.throws("must not cross", function()
			Design.auditScene3D({ parts = {} }, { minFrameHeightShare = 1, maxFrameHeightShare = 0 })
		end)
	end)
end)

describe("design motion audit", function()
	it("reports a planted foot once, at its worst slide", function()
		local config: Evidence.DesignMotionConfig = { maxFootSkateSpeed = 1 }
		local found = Design.auditMotion(
			{ frame(0, 0, 0, true), frame(0.5, 0, 1, true), frame(1, 0, 3, true), frame(1.5, 0, 3.5, true) },
			config
		)
		expect(codes(found)):toEqual { "left foot_skate" }
		expect(found[1].detail):toBe "slides at 4 studs/s while planted at 1 s, the limit is 1 (frames: 2)"
		expect(Design.auditMotion({ frame(0, 0, 0, true), frame(0.5, 0, 9, false) }, config)):toEqual {}
		expect(Design.auditMotion({ frame(0, 0, 0, false), frame(0.5, 0, 9, true) }, config)):toEqual {}
		expect(Design.auditMotion({ frame(0, 0, nil, true), frame(0.5, 0, 9, true) }, config)):toEqual {}
	end)

	it("reports root teleports and joint pops past their limits", function()
		local samples =
			{ frame(0, 0, nil, nil, nil, 10), frame(1, 2, nil, nil, nil, 45), frame(2, 7, nil, nil, nil, 46) }
		expect(Design.auditMotion(samples, { maxRootStepDistance = 5, maxJointPopDeg = 46 })):toEqual {}
		local found = Design.auditMotion(samples, { maxRootStepDistance = 4, maxJointPopDeg = 40 })
		expect(codes(found)):toEqual { "joints joint_pop", "root root_teleport" }
		expect(found[1].detail):toBe "turn 46 degrees in one frame at 2 s, the limit is 40 (frames: 2)"
	end)

	it("reports the longest frozen pose and ignores unhashed frames", function()
		local samples = {
			frame(0, 0, nil, nil, "a"),
			frame(1, 0, nil, nil, "a"),
			frame(2, 0, nil, nil, "b"),
			frame(3, 0, nil, nil, "b"),
			frame(4, 0, nil, nil, "b"),
		}
		expect(Design.auditMotion(samples, { maxStaticSeconds = 2 })):toEqual {}
		local found = Design.auditMotion(samples, { maxStaticSeconds = 0.5 })
		expect(codes(found)):toEqual { "pose pose_frozen" }
		expect(found[1].detail):toBe "does not change for 2 s from 2 s, the limit is 0.5 s"
		expect(Design.auditMotion({ frame(0, 0), frame(9, 0) }, { maxStaticSeconds = 0 })):toEqual {}
	end)

	it("reports a loop seam at the root and at each foot", function()
		local samples = { frame(0, 0, 0), frame(1, 5, 5), frame(2, 1, 3) }
		expect(codes(Design.auditMotion(samples, { looping = true, maxLoopSeamDistance = 0.5 }))):toEqual {
			"left loop_seam_jump",
			"root loop_seam_jump",
		}
		expect(codes(Design.auditMotion(samples, { looping = true, maxLoopSeamDistance = 1 }))):toEqual {
			"left loop_seam_jump",
		}
		expect(Design.auditMotion(samples, { maxLoopSeamDistance = 0 })):toEqual {}
	end)

	it("reports peers in one phase and refuses frames out of order", function()
		expect(codes(Design.auditMotion({ frame(0, 0) }, { phaseLockedPeers = 2 }))):toEqual {
			"peers phase_locked_peers",
		}
		expect(Design.auditMotion({ frame(0, 0) }, { phaseLockedPeers = 0 })):toEqual {}
		Brief.throws("later than the frame before", function()
			Design.auditMotion({ frame(1, 0), frame(1, 0) }, {})
		end)
		Brief.throws("finite", function()
			Design.auditMotion({ frame(0, math.huge) }, {})
		end)
	end)
end)

describe("design audio audit", function()
	it("reports unrouted sounds only on request", function()
		local sounds: { Evidence.DesignSoundSample } =
			{ { id = "a" }, { id = "b", soundGroup = "" }, { id = "c", soundGroup = "effects" } }
		expect(codes(Design.auditAudio(sounds, { requireSoundGroup = true }))):toEqual {
			"a unrouted_sound",
			"b unrouted_sound",
		}
		expect(Design.auditAudio(sounds, {})):toEqual {}
	end)

	it("needs one measured peak that a player could hear", function()
		local config: Evidence.DesignAudioConfig = { requireAudible = true }
		local missing = { "audio missing_audio" }
		expect(codes(Design.auditAudio({}, config))):toEqual(missing)
		expect(codes(Design.auditAudio({ { id = "a" } }, config))):toEqual(missing)
		expect(codes(Design.auditAudio({ { id = "a", peakDb = -math.huge }, { id = "b", peakDb = -61 } }, config))):toEqual(
			missing
		)
		expect(Design.auditAudio({ { id = "a", peakDb = -61 }, { id = "b", peakDb = -60 } }, config)):toEqual {}
		expect(codes(Design.auditAudio({ { id = "a", peakDb = -30 } }, { requireAudible = true, minPeakDb = -20 }))):toEqual(
			missing
		)
		expect(Design.auditAudio({}, {})):toEqual {}
	end)

	it("reports clipping past the default or the configured peak", function()
		expect(Design.auditAudio({ { id = "a", peakDb = -0.5 } }, {})):toEqual {}
		expect(codes(Design.auditAudio({ { id = "a", peakDb = -0.4 } }, {}))):toEqual { "a audio_clipping" }
		expect(codes(Design.auditAudio({ { id = "a", peakDb = -2 } }, { maxPeakDb = -3 }))):toEqual { "a audio_clipping" }
	end)

	it("reports sounds that miss the visual impact on either side", function()
		local config: Evidence.DesignAudioConfig = { visualImpactSeconds = 1, maxSyncLatencyMs = 100 }
		local found = Design.auditAudio({
			{ id = "early", startedAtSeconds = 0.75 },
			{ id = "edge", startedAtSeconds = 1.1 },
			{ id = "late", startedAtSeconds = 1.25 },
			{ id = "unknown" },
		}, config)
		expect(codes(found)):toEqual { "early audio_sync_late", "late audio_sync_late" }
		expect(found[1].detail):toBe "starts 250 ms before the visual impact, the limit is 100 ms"
	end)

	it("raises on peaks and limits that no comparison could judge", function()
		Brief.throws("peakDb", function()
			Design.auditAudio({ { id = "a", peakDb = math.nan } }, {})
		end)
		Brief.throws("must not cross", function()
			Design.auditAudio({}, { minPeakDb = 0 })
		end)
	end)
end)

describe("design readability audit", function()
	it("compares the subject with its backdrop in both directions", function()
		local config: Evidence.DesignReadabilityConfig = { minContrastDelta = 0.2 }
		expect(Design.auditReadability({ subjectLuma = 0.6, backdropLuma = 0.4 }, config)):toEqual {}
		expect(codes(Design.auditReadability({ subjectLuma = 0.5, backdropLuma = 0.4 }, config))):toEqual {
			"subject low_value_separation",
		}
		expect(codes(Design.auditReadability({ subjectLuma = 0.4, backdropLuma = 0.5 }, config))):toEqual {
			"subject low_value_separation",
		}
	end)

	it("reports crushed, blown and flat frames past their share", function()
		local sample: Evidence.DesignReadabilitySample = {
			subjectLuma = 1,
			backdropLuma = 0,
			crushedBlackShare = 0.2,
			blownWhiteShare = 0.3,
			dominantBandShare = 0.6,
		}
		expect(Design.auditReadability(sample, {
			maxCrushedBlackShare = 0.2,
			maxBlownWhiteShare = 0.3,
			maxDominantBandShare = 0.6,
		})):toEqual {}
		expect(codes(Design.auditReadability(sample, {
			maxCrushedBlackShare = 0.1,
			maxBlownWhiteShare = 0.2,
			maxDominantBandShare = 0.5,
		}))):toEqual { "frame blown_whites", "frame crushed_blacks", "frame flat_luminance_band" }
		Brief.throws("subjectLuma", function()
			Design.auditReadability({ subjectLuma = math.nan, backdropLuma = 0 }, {})
		end)
	end)
end)

describe("design packets across domains", function()
	it("carries every domain in one manifest that survives JSON", function()
		local artifact: Evidence.DesignArtifact = {
			spec = capture "all",
			actualPath = "all.png",
			scene3d = { sample = { parts = { part("a|b", 0, 1, false) } }, config = { requireAttached = true } },
			motion = { sample = { frame(0, 0), frame(1, 1) }, config = { maxRootStepDistance = 1 } },
			audio = { sample = {}, config = { requireAudible = true } },
			readability = { sample = { subjectLuma = 1, backdropLuma = 0 }, config = { minContrastDelta = 0.5 } },
		}
		local plain: Evidence.DesignArtifact = { spec = capture "plain", actualPath = "plain.png" }
		local packet = Design.buildPacket("run-1", "abc123", { artifact, plain })
		local manifest = packet.manifest
		local entry = manifest.entries[1]
		expect({ manifest.schema, manifest.ok }):toEqual { "verify.design-packet.v1", false }
		expect(problems(entry)):toEqual {}
		expect(assert(entry.scene3d).errors):toBe(1)
		expect(assert(entry.audio).clean):toBe(false)
		expect(entry.motion):toEqual { audited = true, clean = true, errors = 0, warnings = 0, findings = {} }
		expect(assert(entry.readability).clean):toBe(true)
		expect(Lute.parse(Lute.encode(manifest))):toEqual(manifest)
		expect(packet.markdown):toContain "| Strip | Layout | Audits |"
		expect(packet.markdown):toContain(
			"| not audited | scene3d: 1 errors, 0 warnings: detached_part a\\|b; motion: clean; "
				.. "audio: 1 errors, 0 warnings: missing_audio audio; readability: clean |"
		)
		expect(packet.markdown):toContain "| plain.png | - | - | not audited | - |"
		expect(packet.markdown):toContain "[detached_part] error: a\\|b is visible but not attached"
	end)

	it("refuses an error in any single domain", function()
		local bad: { Evidence.DesignFinding } = { { code = "x", elementId = "y", detail = "z", severity = "error" } }
		local inputs: { Evidence.DesignArtifact } = {
			{ spec = capture "a", actualPath = "a.png", scene3d = { findings = bad } },
			{ spec = capture "a", actualPath = "a.png", motion = { findings = bad } },
			{ spec = capture "a", actualPath = "a.png", audio = { findings = bad } },
			{ spec = capture "a", actualPath = "a.png", readability = { findings = bad } },
		}
		for _, artifact in inputs do
			local manifest = Design.buildPacket("r", "c", { artifact }).manifest
			expect({ manifest.ok, #manifest.entries[1].problems == 0 }):toEqual { false, true }
		end
	end)

	it("joins finished findings with its own, lets warnings pass and leaves the input alone", function()
		local finished: { Evidence.DesignFinding } =
			{ { code = "custom", elementId = "z", detail = "is odd", severity = "warn" } }
		local warned = Design.buildPacket("r", "c", {
			{ spec = capture "a", actualPath = "a.png", audio = { findings = finished } },
		}).manifest
		expect({ warned.ok, assert(warned.entries[1].audio).warnings == 1 }):toEqual { true, true }
		local joined = Design.buildPacket("r", "c", {
			{
				spec = capture "a",
				actualPath = "a.png",
				audio = { findings = finished, sample = { { id = "a", peakDb = 0 } }, config = {} },
			},
		}).manifest
		local summary = assert(joined.entries[1].audio)
		expect({ joined.ok, #finished == 1 }):toEqual { false, true }
		expect({ summary.findings[1].code, summary.findings[2].code }):toEqual { "audio_clipping", "custom" }
	end)

	it("refuses inputs that nothing audited", function()
		local manifest = Design.buildPacket("r", "c", {
			{
				spec = capture "a",
				actualPath = "a.png",
				scene3d = { sample = { parts = {} } },
				motion = { sample = {}, config = {} },
				audio = {},
				readability = { config = {} },
			},
		}).manifest
		local entry = manifest.entries[1]
		expect(manifest.ok):toBe(false)
		expect(problems(entry)):toEqual {
			"motion_empty",
			"scene3d_unconfigured",
			"audio_unconfigured",
			"readability_unconfigured",
		}
		expect(assert(entry.scene3d).audited):toBe(false)
	end)

	it("adds nothing for callers without the new inputs", function()
		local packet = Design.buildPacket("r", "c", { { spec = capture "a", actualPath = "a.png" } })
		local entry = packet.manifest.entries[1]
		expect(packet.manifest.ok):toBe(true)
		expect({ entry.scene3d == nil, entry.motion == nil, entry.audio == nil, entry.readability == nil }):toEqual {
			true,
			true,
			true,
			true,
		}
		expect(packet.markdown):toContain "| Strip | Layout |\n"
	end)
end)

return nil
