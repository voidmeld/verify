--!strict

local Test = require "./harness"
local throws = require("./brief").throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Lute = require "../src/lute"
local Place = require "../src/scenario"
local temporary = require "./temporary"

local COMMIT = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
local TREE = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

local function png(width: number, height: number): string
	return "\137PNG\r\n\26\n\0\0\0\13IHDR" .. string.pack(">I4I4", width, height) .. "\8\6\0\0\0"
end

local function jpeg(width: number, height: number): string
	local sof = string.pack(">BBHBHHB", 0xFF, 0xC0, 11, 8, height, width, 1) .. "\1\17\0"
	return "\255\216" .. sof .. "\255\217"
end

local function image(name: string, at: number, reference: string, mediaType: string): { [string]: unknown }
	return { name = name, at = at, image = { reference = reference, mediaType = mediaType } }
end

local function clip(from: string, to: string, path: string, seconds: number): { [string]: unknown }
	return { name = from .. "-" .. to, from = from, to = to, status = "completed", path = path, seconds = seconds }
end

local function receiptOf(
	root: string,
	name: string,
	viewport: string,
	imageBytes: string,
	ext: string,
	overrides: { [string]: unknown }?
): string
	local dir = root .. "/" .. name
	fs.createDirectory(dir .. "/frames/clips", { makeParents = true })
	local imagePath = dir .. "/frames/01-arrival." .. ext
	local clipPath = dir .. "/frames/clips/arrival-walk.mp4"
	local evidencePath = dir .. "/evidence.json"
	fs.writeStringToFile(imagePath, imageBytes)
	fs.writeStringToFile(clipPath, "mp4-bytes")
	fs.writeStringToFile(evidencePath, "{}")
	local fields: { [string]: unknown } = {
		runId = name,
		scenarioId = "town.arrival",
		commit = COMMIT,
		tree = TREE,
		viewport = viewport,
		status = "done",
		ok = true,
		checkpoints = {
			image("arrival", 1.5, imagePath, if ext == "png" then "image/png" else "image/jpeg"),
		},
		recordings = { clip("arrival", "walk", clipPath, 4.2) },
		checks = {
			{ name = "zero_console_errors", ok = true, detail = "client=0 server=0" },
			{ name = "exact_product_sha", ok = true, detail = "matched" },
		},
		measurements = Place.metrics.reduceAll {
			subject_under_hud_px = { 0, 0 },
			actor_foot_gap_studs = { 0.01, 0.04 },
		},
		missingImages = {},
		unobserved = {},
		unreported = {},
		unusable = {},
		evidence = evidencePath,
	}
	for k, v in overrides or {} do
		fields[k] = v
	end
	local receiptPath = dir .. "/run.json"
	fs.writeStringToFile(receiptPath, Lute.encode(fields))
	return receiptPath
end

local function codes(result: Lute.ScenarioReadyResult): { string }
	local out: { string } = {}
	for _, finding in result.findings do
		out[#out + 1] = finding.code
	end
	return out
end

describe("scenario review readiness", function()
	it(
		"passes a multi-viewport PNG and JPEG sweep matching commit, sizes, clips, checks and limits",
		function(_, context)
			local root = temporary(context, "verify-ready-pass")
			local desktopProfile = Lute.scenario.viewport.profile "desktop"
			local desktop =
				receiptOf(root, "desktop-run", "desktop", png(desktopProfile.width, desktopProfile.height), "png")
			local phone = receiptOf(root, "phone-run", "phone_portrait", jpeg(390, 844), "jpg")
			local result = Lute.scenario.checkReady({ desktop, phone }, {
				expectedCommit = COMMIT,
				expectedTree = TREE,
				expectedScenarioId = "town.arrival",
				requiredViewports = { "desktop", "phone_portrait" },
				viewportSizes = { desktop = desktopProfile, phone_portrait = { width = 390, height = 844 } },
				requiredCheckpoints = { "arrival" },
				requiredClips = { "arrival-walk" },
				minClipSeconds = 2,
				requiredChecks = { "zero_console_errors", "exact_product_sha" },
				limits = { subject_under_hud_px = { max = 0 }, actor_foot_gap_studs = { max = 0.2 } },
				requireEvidence = true,
			})
			expect(result.ready):toBe(true)
			expect(result.findings):toEqual {}
			expect(#result.runs):toBe(2)
			expect(Lute.scenario.explainReady(result)):toBe "scenario-ready: ready (2 run(s))"
		end
	)

	it("accepts pre-loaded SavedRun records and allows requireOk=false", function(_, context)
		local root = temporary(context, "verify-ready-saved")
		local failing = receiptOf(root, "diag-run", "desktop", png(1920, 1080), "png", {
			ok = false,
			checks = { { name = "zero_console_errors", ok = false, detail = "1 error" } },
		})
		local saved = Lute.scenario.readRun(failing)
		local blocked = Lute.scenario.checkReady({ saved }, {})
		expect(blocked.ready):toBe(false)
		expect(codes(blocked)):toEqual { "run-failed" }

		local allowed = Lute.scenario.checkReady({ saved }, { requireOk = false })
		expect(allowed.ready):toBe(true)
	end)

	it("catches wrong JPEG viewport dimensions, revision drift, missing files and metric breaches", function(_, context)
		local root = temporary(context, "verify-ready-defects")
		local phone = receiptOf(root, "phone-bad", "phone_portrait", jpeg(390, 864), "jpg", {
			commit = "cccccccccccccccccccccccccccccccccccccccc",
			tree = "dddddddddddddddddddddddddddddddddddddddd",
			scenarioId = "other.scene",
			measurements = Place.metrics.reduceAll { subject_under_hud_px = { 0, 14 } },
		})
		local result = Lute.scenario.checkReady({ phone }, {
			expectedCommit = COMMIT,
			expectedTree = TREE,
			expectedScenarioId = "town.arrival",
			requiredViewports = { "desktop", "phone_portrait" },
			viewportSizes = { phone_portrait = { width = 390, height = 844 } },
			requiredCheckpoints = { "arrival", "combat" },
			requiredClips = { "arrival-walk", "combat-clash" },
			minClipSeconds = 5,
			requiredChecks = { "zero_console_errors", "visible_map" },
			limits = { subject_under_hud_px = { max = 0 } },
		})
		expect(result.ready):toBe(false)
		expect(codes(result)):toEqual {
			"clip-short",
			"commit-mismatch",
			"metric-limit",
			"missing-check",
			"missing-checkpoint",
			"missing-clip",
			"missing-viewport",
			"scenario-mismatch",
			"tree-mismatch",
			"viewport-size",
		}
		local text = Lute.scenario.explainReady(result)
		expect(text):toContain "scenario-ready: blocked (10 finding(s))"
		expect(text):toContain "[viewport-size] phone_portrait / arrival: got 390x864, expected 390x844"
		expect(text):toContain "[missing-viewport] desktop: no usable run recorded for viewport desktop"
	end)

	it("reports corrupt images, missing files, late holds, incomplete clips and missing evidence", function(_, context)
		local root = temporary(context, "verify-ready-files")
		local dir = root .. "/broken-files"
		local bad = image("bad_image", 1, dir .. "/not-an-image.png", "image/png")
		bad.late = true
		local partial = clip("a", "b", dir .. "/frames/clips/arrival-walk.mp4", 3)
		partial.name, partial.status = "partial_clip", "partial"
		local empty = clip("b", "c", dir .. "/empty.mp4", 3)
		empty.name = "empty_clip"
		local run = receiptOf(root, "broken-files", "desktop", png(1280, 720), "png", {
			checkpoints = { bad, image("gone_image", 2, dir .. "/missing.png", "image/png") },
			recordings = { partial, empty },
			checks = { { name = "console", ok = false, detail = "boom" } },
			ok = false,
			missingImages = { "hero_shot" },
			unobserved = { "outro" },
			evidence = dir .. "/missing-evidence.json",
		})
		fs.writeStringToFile(dir .. "/not-an-image.png", "plain text")
		fs.writeStringToFile(dir .. "/empty.mp4", "")
		local result = Lute.scenario.checkReady({ run }, {
			requireOk = false,
			requiredClips = { "partial_clip", "empty_clip" },
			requiredChecks = { "console" },
			requireEvidence = true,
		})
		expect(result.ready):toBe(false)
		expect(codes(result)):toEqual {
			"clip-incomplete",
			"failed-check",
			"invalid-image",
			"late-checkpoint",
			"missing-evidence",
			"missing-file",
			"missing-file",
			"missing-image",
			"unobserved",
		}
	end)

	it("reports empty input lists and unreadable or refused receipts without raising", function(_, context)
		local root = temporary(context, "verify-ready-unusable")
		local empty = Lute.scenario.checkReady({}, { requiredViewports = { "desktop" } })
		expect(empty.ready):toBe(false)
		expect(codes(empty)):toEqual { "missing-viewport", "no-runs" }

		local stopped = root .. "/stopped.json"
		fs.writeStringToFile(stopped, Lute.encode { status = "faulted", stage = "drive", detail = "lost Studio" })
		local broken = Lute.scenario.checkReady({ stopped, root .. "/absent.json" }, {})
		expect(broken.ready):toBe(false)
		expect(codes(broken)):toEqual { "unusable-run", "unusable-run" }
		expect(#broken.runs):toBe(0)
	end)

	it("rejects invalid contract settings", function()
		local function refused(reason: string, contract: Lute.ScenarioReadyContract)
			throws(reason, Lute.scenario.checkReady, {}, contract)
		end
		refused("minClipSeconds", { minClipSeconds = 0 })
		refused("positive whole number", { viewportSizes = { desktop = { width = 0, height = 720 } } })
	end)
end)

return nil
