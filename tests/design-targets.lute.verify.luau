--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Evidence = require "../src/evidence"
local Lute = require "../src/lute"

local Design, Compare = Evidence.design, Lute.designCompare

local VIEWPORT: Evidence.DesignLayoutConfig =
	{ viewport = { x = 0, y = 0, width = 400, height = 800 }, safeTop = 40, safeBottom = 30 }
local OPTIONS: Lute.DesignCompareOptions = { command = { "encoder", "--quiet" }, directory = "out", frames = 4 }

local function rect(x: number, y: number, width: number, height: number): Evidence.DesignRect
	return { x = x, y = y, width = width, height = height }
end

local function audit(elements: { Evidence.DesignLayoutElement }, config: Evidence.DesignLayoutConfig?): { string }
	local out: { string } = {}
	for index, finding in Design.auditLayout(elements, config or VIEWPORT) do
		out[index] = ("%s %s %s"):format(finding.elementId, finding.code, finding.severity)
	end
	return out
end

local function still(target: string?, elements: { Evidence.DesignLayoutElement }?): Evidence.DesignArtifact
	return {
		spec = {
			document = "menu.md",
			space = "2d",
			id = "home",
			kind = "still",
			view = "phone",
			targetPath = target,
			note = "warm | bright",
		},
		actualPath = "shots/home.png",
		elements = elements,
	}
end

local function clip(heard: boolean?, seconds: number?): Evidence.DesignArtifact
	return {
		spec = {
			document = "effects.md",
			space = "3d",
			id = "burst",
			kind = "clip",
			sequence = "open",
			audio = true,
			targetPath = "targets/burst.mp4",
		},
		actualPath = "clips/burst.mp4",
		stripPath = "clips/burst-strip.png",
		audioObserved = heard,
		durationSeconds = seconds,
	}
end

local function problems(packet: Evidence.DesignPacket, index: number): { string }
	local out: { string } = {}
	for at, problem in packet.manifest.entries[index].problems do
		out[at] = problem.code
	end
	return out
end

describe("design layout audit", function()
	it("accepts a sound layout and ignores hidden elements", function()
		expect(audit {
			{ id = "play", rect = rect(20, 100, 48, 48), interactive = true },
			{ id = "title", rect = rect(-1, 200, 402, 40) },
			{ id = "hidden", rect = rect(-90, 0, 0, 0), visible = false, clipped = true, textTruncated = true },
		}):toEqual {}
	end)

	it("reports clipping by the viewport, the parent or the host", function()
		expect(audit {
			{ id = "a", rect = rect(-2, 100, 50, 50) },
			{ id = "b", rect = rect(20, 100, 60, 50), parentRect = rect(20, 100, 50, 50) },
			{ id = "c", rect = rect(20, 100, 50, 50), clipped = true },
		}):toEqual { "a clipped error", "b clipped error", "c clipped error" }
		expect(
			audit({ { id = "a", rect = rect(-2, 100, 50, 50) } }, { viewport = VIEWPORT.viewport, maxOverlapPx = 2 })
		):toEqual {}
	end)

	it("reports truncated text and collapsed bounds", function()
		expect(audit {
			{ id = "label", rect = rect(20, 100, 50, 20), textTruncated = true },
			{ id = "line", rect = rect(20, 200, 50, 0) },
		}):toEqual { "label text_truncated error", "line collapsed_bounds error" }
	end)

	it("reports safe areas, as an error only for a control", function()
		expect(audit {
			{ id = "back", rect = rect(0, 0, 400, 800) },
			{ id = "close", rect = rect(20, 39, 48, 48), interactive = true },
			{ id = "edge", rect = rect(100, 40, 48, 730), interactive = true },
		}):toEqual {
			"back safe_area_overlap warn",
			"back safe_area_overlap warn",
			"close safe_area_overlap error",
		}
	end)

	it("reports small touch targets for controls only", function()
		local elements: { Evidence.DesignLayoutElement } = {
			{ id = "icon", rect = rect(20, 100, 20, 20) },
			{ id = "low", rect = rect(20, 200, 48, 47), interactive = true },
			{ id = "thin", rect = rect(20, 300, 47, 48), interactive = true },
		}
		expect(audit(elements)):toEqual { "low touch_target_small error", "thin touch_target_small error" }
		expect(audit(elements, { viewport = VIEWPORT.viewport, minTouchPx = 44 })):toEqual {}
	end)

	it("reports overlapping sibling controls once in any input order", function()
		local first: Evidence.DesignLayoutElement =
			{ id = "a", rect = rect(20, 100, 60, 60), parentRect = rect(0, 90, 400, 90), interactive = true }
		local second: Evidence.DesignLayoutElement =
			{ id = "b", rect = rect(78, 100, 60, 60), parentRect = rect(0, 90, 400, 90), interactive = true }
		local touching: Evidence.DesignLayoutElement =
			{ id = "c", rect = rect(137, 100, 60, 60), parentRect = rect(0, 90, 400, 90), interactive = true }
		local cousin: Evidence.DesignLayoutElement = { id = "d", rect = rect(20, 100, 60, 60), interactive = true }
		local forward = Design.auditLayout({ first, second, touching, cousin }, VIEWPORT)
		expect(#forward):toBe(1)
		expect({ forward[1].code, forward[1].elementId, forward[1].detail }):toEqual {
			"sibling_overlap",
			"a",
			"overlaps b by 2x60 px",
		}
		expect(Design.auditLayout({ cousin, touching, second, first }, VIEWPORT)):toEqual(forward)
	end)

	it("raises on numbers that no comparison could judge", function()
		Brief.throws("finite", function()
			audit { { id = "a", rect = rect(math.nan, 0, 1, 1) } }
		end)
		Brief.throws("positive size", function()
			audit({}, { viewport = rect(0, 0, 0, 10) })
		end)
	end)
end)

describe("design packets", function()
	it("binds still and clip captures to their targets and survives JSON", function()
		local packet = Design.buildPacket("run-1", "abc123", {
			still("targets/home.png", { { id = "play", rect = rect(20, 100, 48, 48), interactive = true } }),
			clip(true, 2),
		}, { layout = VIEWPORT })
		local manifest = packet.manifest
		expect({ manifest.schema, manifest.ok }):toEqual { "verify.design-packet.v1", true }
		expect(manifest.entries[1].target):toEqual {
			kind = "still",
			path = "targets/home.png",
			note = "warm | bright",
		}
		expect(manifest.entries[1].layout):toEqual {
			audited = true,
			clean = true,
			errors = 0,
			warnings = 0,
			findings = {},
		}
		expect(manifest.entries[2].actual):toEqual {
			path = "clips/burst.mp4",
			stripPath = "clips/burst-strip.png",
			durationSeconds = 2,
			audioObserved = true,
		}
		expect(manifest.entries[2].target):toEqual { kind = "clip", path = "targets/burst.mp4", audio = true }
		expect({ manifest.entries[2].layout.audited, manifest.entries[2].layout.clean }):toEqual { false, false }
		expect(Lute.parse(Lute.encode(manifest))):toEqual(manifest)
	end)

	it("refuses missing audio, files, durations and layout configs", function()
		local blank: Evidence.DesignArtifact = {
			spec = { document = "a", space = "2d", id = "b", kind = "still", audio = true, targetPath = "" },
			actualPath = " ",
		}
		local packet =
			Design.buildPacket("run-1", "abc123", { clip(nil, 0), clip(false, 2), blank, still("t.png", {}) })
		expect(packet.manifest.ok):toBe(false)
		expect(problems(packet, 1)):toEqual { "audio_missing", "duration_invalid" }
		expect(problems(packet, 2)):toEqual { "audio_missing", "duplicate_capture" }
		expect(problems(packet, 3)):toEqual { "actual_missing", "audio_on_still", "target_missing" }
		expect(problems(packet, 4)):toEqual { "layout_unconfigured" }
		expect(packet.markdown):toContain "[audio_missing] the clip requires audio, but none was observed"
		Brief.throws("at least one artifact", Design.buildPacket, "run-1", "abc123", {}, nil)
	end)

	it("picks the layout config of the view and lets warnings pass", function()
		local elements: { Evidence.DesignLayoutElement } = { { id = "back", rect = rect(0, 0, 400, 800) } }
		local small: Evidence.DesignLayoutConfig = { viewport = rect(0, 0, 100, 100) }
		local warned = Design.buildPacket("r", "c", { still(nil, elements) }, {
			layout = small,
			layouts = { phone = VIEWPORT },
		})
		local layout = warned.manifest.entries[1].layout
		expect({ warned.manifest.ok, layout.clean }):toEqual { true, true }
		expect({ layout.errors, layout.warnings }):toEqual { 0, 2 }
		expect(Design.buildPacket("r", "c", { still(nil, elements) }, { layout = small }).manifest.ok):toBe(false)
	end)

	it("lists every capture in the Markdown brief", function()
		local markdown = Design.buildPacket("run-1", "abc123", {
			still(nil, { { id = "go|now", rect = rect(20, 100, 10, 10), interactive = true } }),
			clip(true, 2),
		}, { layout = VIEWPORT }).markdown
		expect(markdown):toContain "Run run-1, commit abc123: refused."
		expect(markdown):toContain(
			"| menu.md | home | phone | still | shots/home.png | - | - | "
				.. "1 errors, 0 warnings: touch_target_small go\\|now |"
		)
		expect(markdown):toContain(
			"| effects.md | burst | - | clip + audio | clips/burst.mp4 | targets/burst.mp4 "
				.. "| clips/burst-strip.png | not audited |"
		)
		expect(markdown):toContain "[touch_target_small] error: go\\|now is 10x10 px, the minimum is 48 px"
	end)
end)

describe("design comparison sheets", function()
	it("plans a side-by-side still and a time-aligned clip strip", function()
		local packet = Design.buildPacket("run-1", "abc123", { still "t/home.png", clip(true, 2) })
		local plan = Compare.plan(packet.manifest, OPTIONS)
		expect({ plan.schema, plan.runId, #plan.skipped }):toEqual { "verify.design-comparison.v1", "run-1", 0 }
		local pair, strip = plan.sheets[1], plan.sheets[2]
		local side = "scale=-2:1080,setsar=1,format=rgb24"
		expect(pair.command):toEqual {
			"encoder",
			"--quiet",
			"-nostdin",
			"-hide_banner",
			"-loglevel",
			"error",
			"-n",
			"-i",
			"shots/home.png",
			"-i",
			"t/home.png",
			"-filter_complex",
			`[0:v:0]{side}[actual];[1:v:0]{side}[target];[actual][target]hstack=inputs=2[sheet]`,
			"-map",
			"[sheet]",
			"-frames:v",
			"1",
			"out/001-menu-md-home-phone.png",
		}
		expect({ strip.mode, strip.output }):toEqual { "strip", "out/002-effects-md-burst.png" }
		expect(strip.times):toEqual { 0.25, 0.75, 1.25, 1.75 }
		expect(strip.command[13]):toContain "[0:v:0]fps=2.000000,scale=320:180"
		expect(strip.command[13]):toContain "tile=4x1[target];[actual][target]vstack=inputs=2[sheet]"
		expect(Compare.plan(packet.manifest, OPTIONS)):toEqual(plan)
	end)

	it("skips a clip without a duration, leaves out untargeted captures and refuses other schemas", function()
		local manifest = Design.buildPacket("run-1", "abc123", { still(), clip(true) }).manifest
		local plan = Compare.plan(manifest, OPTIONS)
		expect(#plan.sheets):toBe(0)
		expect(plan.skipped):toEqual { { document = "effects.md", id = "burst", reason = "names no clip duration" } }
		expect(Compare.run(plan, function(): (boolean, string?)
			return true, nil
		end)):toEqual { ok = false, results = {} }
		manifest.schema = "other"
		Brief.throws("verify.design-packet.v1", Compare.plan, manifest, OPTIONS)
	end)

	it("runs every sheet through the injected runner and keeps failures", function()
		local packet = Design.buildPacket("run-1", "abc123", { still "t/home.png", clip(true, 2) })
		local plan = Compare.plan(packet.manifest, OPTIONS)
		local seen: { string } = {}
		local outcome = Compare.run(plan, function(sheet: Lute.DesignSheet): (boolean, string?)
			table.insert(seen, sheet.mode)
			return sheet.mode == "strip", if sheet.mode == "strip" then nil else "no input"
		end)
		expect(seen):toEqual { "still", "strip" }
		expect(outcome):toEqual {
			ok = false,
			results = {
				{ output = "out/001-menu-md-home-phone.png", ok = false, detail = "no input" },
				{ output = "out/002-effects-md-burst.png", ok = true },
			},
		}
		expect(Compare.run(plan, function(): (boolean, string?)
			return true, nil
		end).ok):toBe(true)
	end)
end)

return nil
