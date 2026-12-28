--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Lute = require "../src/lute"
local temporary = require "./temporary"

local Stitcher = Lute.clipStitcher

local ENCODER = [[
for last; do :; done
case "$last" in
*.raw)
  printf 'Duration: 00:01:02.50, start: 0\n  Stream #0:0: Video: h264, yuv420p, 128x72, 30 fps\n  Stream #0:1: Audio: aac\n' >&2
  head -c 4608 /dev/zero > "$last" ;;
*broken*) echo 'no such filter' >&2; exit 1 ;;
*silent*) : ;;
*) printf '%s\n' "$@" > "$last" ;;
esac
]]

local function encoder(): Lute.StitchEncoder
	return { command = { "sh", "-c", ENCODER, "encoder" }, seconds = 20 }
end

local function levels(values: { number }): { buffer }
	local frames: { buffer } = {}
	for index, value in values do
		frames[index] = buffer.create(4)
		buffer.fill(frames[index], 0, value)
	end
	return frames
end

local function clip(take: string, index: string, status: string?): Lute.StitchClip
	return {
		name = take .. index,
		from = ("%s_%s_from"):format(take, index),
		to = ("%s_%s_to"):format(take, index),
		status = status or "completed",
		path = ("%s-%s.mp4"):format(take, index),
	}
end

local function probe(values: { number }, change: { width: number?, sound: boolean? }?): Lute.StitchProbe
	return {
		seconds = #values / 2,
		width = if change ~= nil and change.width ~= nil then change.width else 128,
		height = 72,
		sound = change == nil or change.sound ~= false,
		frames = levels(values),
		framesPerSecond = 2,
	}
end

describe("clip stitcher", function()
	it("groups numbered segments into takes and ignores other clips", function()
		local takes = Stitcher.takes {
			clip("walk", "02"),
			clip("ride", "01"),
			clip("walk", "01"),
			{ name = "door", from = "door_open", to = "door_shut", status = "completed" },
			{ name = "odd", from = "odd_01_from", to = "odd_02_to", status = "completed" },
		}
		expect(#takes):toBe(2)
		expect({ takes[1].name, takes[1].segments[1].index, takes[1].segments[2].index }):toEqual { "walk", 1, 2 }
	end)

	it("trims still frames from both ends of a segment", function()
		local seen = probe { 0, 0, 0, 9, 18, 27, 27, 27 }
		local from, to = Stitcher.window(seen)
		expect({ from, to }):toEqual { 1, 3 }
		expect({ Stitcher.window(seen, { activeSeconds = 1.5 }) }):toEqual { 1, 2.5 }
		expect({ Stitcher.window(probe { 5, 5, 5, 5 }, { leadSeconds = 0.5 }) }):toEqual { 0.5, 2 }
	end)

	it("plans seams, pauses and sound over a take", function()
		local first, second = table.clone(clip("walk", "01")), table.clone(clip("walk", "02"))
		local take: Lute.StitchTake = {
			name = "walk",
			segments = {
				{
					index = 1,
					clip = {
						name = first.name,
						from = first.from,
						to = first.to,
						status = "completed",
						path = first.path,
						stoppedAt = 10,
					},
				},
				{
					index = 2,
					clip = {
						name = second.name,
						from = second.from,
						to = second.to,
						status = "completed",
						path = second.path,
						startedAt = 12,
					},
				},
			},
		}
		local plan, problems = Stitcher.plan(take, {
			minimumSeconds = 3,
			probe = function(path): (Lute.StitchProbe?, string?)
				return probe({ 0, 9, 18, 27 }, { sound = path == "walk-01.mp4" }), nil
			end,
		})
		expect(problems):toEqual {}
		expect({ plan.seconds, plan.sound, #plan.parts }):toEqual { 4, false, 2 }
		expect({ plan.parts[2].seam, plan.parts[2].pause }):toEqual { 2, 2 }
	end)

	it("names every reason a take cannot be joined", function()
		local function issue(clips: { Lute.StitchClip }, seen: Lute.StitchProbe?, active: number?): string
			local take = Stitcher.takes(clips)[1]
			local _, problems = Stitcher.plan(take, {
				active = if active ~= nil then { walk_01_to = active } else nil,
				minimumSeconds = 60,
				maximumSegmentSeconds = 5,
				probe = function(path): (Lute.StitchProbe?, string?)
					if path == "walk-02.mp4" then
						return probe({ 0, 9 }, { width = 64 }), nil
					end
					return seen, if seen == nil then "torn" else nil
				end,
			})
			return table.concat(problems, "; ")
		end
		local moving = probe { 0, 9, 18, 27 }
		expect(issue({ clip("walk", "02") }, moving)):toBe "walk has segment 2 where 1 belongs"
		expect(issue({ clip("walk", "01", "failed") }, moving)):toBe "walk01 is failed"
		expect(issue({ clip("walk", "01") }, nil)):toBe "walk01: torn"
		expect(issue({ clip("walk", "01"), clip("walk", "02") }, moving)):toContain "walk02 is 64x72"
		expect(issue({ clip("walk", "01") }, moving)):toBe "walk holds 2.0 s, 60 s are wanted"
		expect(issue({ clip("walk", "01") }, moving, 9)):toContain "keeps 2.0 of 9.0 active seconds"
		local long: { number } = {}
		for index = 1, 12 do
			long[index] = index * 9
		end
		expect(issue({ clip("walk", "01") }, probe(long))):toContain "over the limit of 5 s"
	end)

	it("probes and joins through a bounded caller command", function(_, context)
		local root = temporary(context, "verify-stitch-specs")
		local seen = assert(Stitcher.prober(encoder())(root .. "/in.mp4"))
		expect({ seen.seconds, seen.width, seen.height, seen.sound, #seen.frames }):toEqual { 62.5, 128, 72, true, 2 }

		local plan: Lute.StitchPlan = {
			take = "walk",
			seconds = 3,
			sound = true,
			parts = {
				{ path = "a.mp4", from = 0.5, to = 2, seam = 0 },
				{ path = "b.mp4", from = 0, to = 1.5, seam = 1.5 },
			},
		}
		local output = root .. "/walk.mp4"
		Stitcher.stitch(plan, output, encoder())
		expect(fs.readFileToString(output)):toContain(
			"[0:v:0]trim=start=0.500:end=2.000,setpts=PTS-STARTPTS,fps=30,format=yuv420p[v0];"
				.. "[0:a:0]atrim=start=0.500:end=2.000,asetpts=PTS-STARTPTS[a0];"
		)
		expect(fs.readFileToString(output)):toContain "[v0][a0][v1][a1]concat=n=2:v=1:a=1[v][a]"
		expect(function()
			Stitcher.stitch(plan, output, encoder())
		end):toThrow "already exists"
		expect(function()
			Stitcher.stitch(plan, root .. "/broken.mp4", encoder())
		end):toThrow "no such filter"
		expect(function()
			Stitcher.stitch(plan, root .. "/silent.mp4", encoder())
		end):toThrow "wrote no clip"
		plan.sound = false
		expect(table.find(Stitcher.arguments(plan, "o.mp4", { command = { "encoder" } }), "[a]")):toBe(nil)
	end)

	it("reports a command that cannot read the clip", function()
		local seen, issue = Stitcher.prober { command = { "sh", "-c", "echo torn >&2; exit 1", "encoder" } } "in.mp4"
		expect(seen):toBe(nil)
		expect(issue or ""):toContain "torn"
	end)
end)

return nil
