--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Codec = require "../src/codec"
local Evidence = require "../src/evidence"

local Pins, Prejudge = Evidence.rowPins, Evidence.prejudge

local LEDGER = table.concat({
	"| Id | Need | Proof | Status |",
	"| --- | --- | --- | --- |",
	"| AB-01 | opens \\| closes | `door_opens` | pass |",
	"| AB-02 | glows | `lamp_lit` new: `lamp_flickers` | open |",
	"| AB-03 | turns | `wheel_turns` | pass, but console unmeasured |",
	"| AB-04 | sings | | open |",
	"| AB-05 | rings | `bell_rings` | **PASS** |",
}, "\n")

local FORMAT: Evidence.RowFormat = { id = "AB%-%d%d", minimumCells = 4, plannedMarker = "new:" }

local function codes(verdict: Evidence.RowVerdict): { string }
	local out: { string } = {}
	for index, finding in verdict.findings do
		out[index] = finding.id .. " " .. finding.code
	end
	return out
end

local function plane(width: number, height: number, flat: boolean): Codec.LumaPlane
	local luma = buffer.create(width * height)
	for index = 0, width * height - 1 do
		buffer.writeu8(luma, index, if flat then 90 else index * 7 % 256)
	end
	return Codec.frameLuminance.plane(width, height, luma)
end

local function grey(level: number): buffer
	local frame = buffer.create(16)
	buffer.fill(frame, 0, level)
	return frame
end

describe("acceptance row pins", function()
	it("reads ids, escaped cells, pins and status from a table", function()
		local rows = Pins.rows(LEDGER, "ledger.md", FORMAT)
		expect(#rows):toBe(5)
		expect({ rows[1].id, rows[1].line, rows[1].cells[2] }):toEqual { "AB-01", 3, "opens \\| closes" }
		expect({ rows[2].pins, rows[2].planned, rows[2].passing }):toEqual { { "lamp_lit" }, true, false }
		expect({ rows[3].passing, rows[3].contradicted }):toEqual { true, true }
		expect(rows[5].passing):toBe(true)
		expect(#Pins.rows(LEDGER, "ledger.md", { id = "XY%-%d%d" })):toBe(0)
	end)

	it("refuses passing rows without live proof and counts open rows against a baseline", function()
		local rows = Pins.rows(LEDGER, "ledger.md", FORMAT)
		local known = { door_opens = true, wheel_turns = true, lamp_lit = true }
		local verdict = Pins.judge(rows, { known = known, baseline = 2 })
		expect(verdict.ok):toBe(false)
		expect(codes(verdict)):toEqual { "AB-03 contradicted-pass", "AB-05 missing-pin" }
		expect(verdict.unpinned):toEqual { "AB-04", "AB-05" }

		local clean = { rows[1], rows[2], rows[4] }
		expect(Pins.judge(clean, { known = known, baseline = 1 }).ok):toBe(true)
		expect(Pins.judge(clean, { known = known }).ok):toBe(false)
		expect(Pins.explain(Pins.judge(clean, { known = known, baseline = 3 }))):toContain "lower the baseline to 1"
	end)

	it("refuses an open row that cites a pin which must already exist", function()
		local rows = Pins.rows(LEDGER, "ledger.md", FORMAT)
		local verdict = Pins.judge({ rows[2] }, {
			known = {},
			baseline = 1,
			mustExist = function(pin: string): boolean
				return pin == "lamp_lit"
			end,
		})
		expect(codes(verdict)):toEqual { "AB-02 missing-pin" }
		expect(codes(Pins.judge({ rows[1], rows[1] }, { known = { door_opens = true } }))):toEqual {
			"AB-01 duplicate-row",
		}
	end)

	it("refuses a passing row whose proof is still planned", function()
		local rows = Pins.rows("| AB-09 | x | `a` new: `b` | pass |\n| AB-10 | x | none | pass |", "l.md", FORMAT)
		expect(codes(Pins.judge(rows, { known = { a = true }, baseline = 2 }))):toEqual {
			"AB-09 unpinned-pass",
			"AB-10 unpinned-pass",
		}
	end)
end)

describe("prejudge gate", function()
	local views = { desktop = { width = 40, height = 20 }, desktop_wide = { width = 60, height = 20 } }
	local policy: Evidence.PrejudgePolicy = { commit = "abc", views = views, clipBlock = 16 }
	local steady = { grey(10), grey(11), grey(12), grey(13) }

	local function gate(
		capture: Evidence.PrejudgeCapture,
		frame: Codec.LumaPlane?,
		frames: { buffer }?,
		chosen: Evidence.PrejudgePolicy?
	): { string }
		local result = Prejudge.gate(capture, chosen or policy, {
			frame = function()
				return frame, if frame == nil then "broken" else nil
			end,
			clip = function()
				return if frames ~= nil then { width = 32, height = 16, frames = frames } else nil, nil
			end,
		})
		local out: { string } = {}
		for index, finding in result.findings do
			out[index] = finding.code
		end
		expect(result.ok):toBe(#out == 0)
		return out
	end

	it("matches the longest view name on a word boundary", function()
		expect(Prejudge.viewOf("run/desktop-wide/a.png", views)):toBe "desktop_wide"
		expect(Prejudge.viewOf("run/01_desktop_a.png", views)):toBe "desktop"
		expect(Prejudge.viewOf("run/mydesktops.png", views)):toBe(nil)
		expect(Prejudge.recordedSize { width = 390, height = 844 }):toEqual { width = 384, height = 832 }
	end)

	it("admits a complete capture", function()
		expect(gate({
			frames = { "desktop/a.png" },
			clips = { "desktop/a.mp4" },
			receipts = { { path = "run.json", commit = "abc" } },
		}, plane(40, 20, false), steady)):toEqual {}
	end)

	it("reports every defect of a capture", function()
		expect(gate({
			frames = { "desktop/a.png", "other/b.png" },
			clips = { "desktop/a.mp4" },
			receipts = { { path = "old.json", commit = "def" }, { path = "blank.json" } },
		}, plane(30, 20, true), { grey(10), grey(10), grey(10), grey(200) })):toEqual {
			"clip-snap",
			"flat-frame",
			"flat-frame",
			"stale-receipt",
			"undated-receipt",
			"unknown-view",
			"view-size",
		}
		expect(gate({ frames = { "desktop/a.png" }, clips = { "desktop/a.mp4" }, receipts = {} }, nil, nil)):toEqual {
			"no-receipt",
			"unreadable-clip",
			"unreadable-frame",
		}
		expect(gate({ frames = {}, clips = {}, receipts = { { path = "r", commit = "abc" } } }, nil)):toEqual {
			"no-frames",
		}
	end)

	it("requires declared zero counts and present items to be observed", function()
		local strict: Evidence.PrejudgePolicy = {
			commit = "abc",
			views = views,
			zeroCounts = { "placeholders", "gaps", "holes" },
			requiredPresent = { "mesh-1", "mesh-2" },
			allowNoFrames = true,
		}
		expect(gate({
			frames = {},
			clips = {},
			receipts = { { path = "r", commit = "abc" } },
			counts = { placeholders = 2, gaps = 0 },
			present = { "mesh-1" },
		}, nil, nil, strict)):toEqual { "missing-count", "missing-present", "nonzero-count" }
	end)

	it("ignores fast motion that is steady and a cut before the tail", function()
		expect(Prejudge.snap { grey(0), grey(30), grey(60), grey(90) }):toBe(nil)
		local early = { grey(0), grey(200) }
		for _ = 1, 20 do
			early[#early + 1] = grey(200)
		end
		expect(Prejudge.snap(early)):toBe(nil)
		expect(Prejudge.snap(early, { tailFrames = 30 })):toEqual { frame = 2, step = 200 }
		expect(Prejudge.snap { grey(1) }):toBe(nil)
	end)

	it(
		"exempts matching frame paths from flat-frame while still enforcing size, readability, receipts and clips",
		function()
			local exemptPolicy: Evidence.PrejudgePolicy = {
				commit = "abc",
				views = views,
				clipBlock = 16,
				bandExempt = function(path: string): boolean
					return string.find(path, "modal", 1, true) ~= nil
				end,
			}
			expect(gate({
				frames = { "desktop/modal.png" },
				clips = { "desktop/a.mp4" },
				receipts = { { path = "run.json", commit = "abc" } },
			}, plane(40, 20, true), steady, exemptPolicy)):toEqual {}
			expect(gate({
				frames = { "desktop/modal.png", "desktop/outdoor.png" },
				clips = {},
				receipts = { { path = "run.json", commit = "abc" } },
			}, plane(40, 20, true), nil, exemptPolicy)):toEqual { "flat-frame" }
			expect(gate({
				frames = { "desktop/modal.png" },
				clips = { "desktop/a.mp4" },
				receipts = { { path = "old.json", commit = "def" } },
			}, plane(30, 20, true), { grey(10), grey(10), grey(10), grey(200) }, exemptPolicy)):toEqual {
				"clip-snap",
				"stale-receipt",
				"view-size",
			}
			expect(gate({
				frames = { "desktop/modal.png" },
				clips = {},
				receipts = { { path = "run.json", commit = "abc" } },
			}, nil, nil, exemptPolicy)):toEqual { "unreadable-frame" }
		end
	)
end)

return nil
