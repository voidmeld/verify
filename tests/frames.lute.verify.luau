--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local Core = require "../src/core"
local Lute = require "../src/lute"
local Scenario = require "../src/scenario"
local temporary = require "./temporary"

local PNG = "\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\0\4\0\0\0\2\8\6\0\0\0"

local function saved(context: Core.Context): (string, string)
	local root = temporary(context, "verify-frame-specs")
	fs.writeStringToFile(root .. "/still.png", PNG)
	fs.writeStringToFile(root .. "/clip.mp4", "clip")
	return root .. "/still.png", root .. "/clip.mp4"
end

local function writing(values: string, size: number, channels: number): Lute.FrameDecoder
	return Lute.frames.raw {
		channels = channels,
		argv = function(_: Lute.FrameRequest, output: string): { string }
			return {
				tostring(process.execPath()),
				"run",
				"tests/programs/raw-frames.luau",
				output,
				tostring(size),
				values,
			}
		end,
	}
end

local function refusal(work: () -> ()): string
	local ok, reason: unknown = pcall(work)
	expect(ok):toBe(false)
	return tostring(reason)
end

describe("decoded frames", function()
	it("reads a still through a command into a frame that the pixel measurements accept", function(_, context)
		local still = saved(context)
		local frames = Lute.frames.read(still, writing("255", 4 * 2 * 4, 4))
		expect(#frames):toBe(1)
		expect({ frames[1].width, frames[1].height, frames[1].channels }):toEqual { 4, 2, 4 }
		expect(Scenario.pixels.measure(frames[1]).luma.mean):toBe(1)
	end)

	it("splits the frames of a clip in order and lets two be compared", function(_, context)
		local _, clip = saved(context)
		local frames = Lute.frames.read(clip, writing("0,0,255", 3 * 2 * 3, 3), { fps = 3, width = 3, height = 2 })
		expect(#frames):toBe(3)
		expect(Scenario.pixels.difference(frames[1], frames[2]).changed):toBe(0)
		expect(Scenario.pixels.difference(frames[2], frames[3]).changedFraction):toBe(1)
	end)

	it("gives the decoder the resolved request", function(_, context)
		local still, clip = saved(context)
		local seen: { Lute.FrameRequest } = {}
		local function decoder(request: Lute.FrameRequest): { Scenario.PixelFrame }
			table.insert(seen, request)
			local size = request.width * request.height * 3
			return { { width = request.width, height = request.height, channels = 3, data = buffer.create(size) } }
		end
		Lute.frames.read(still, decoder)
		Lute.frames.read(still, decoder, { crop = { x = 1, y = 0, width = 2, height = 2 } })
		Lute.frames.read(clip, decoder, { fps = 10, from = 0.5, seconds = 2, width = 64, height = 36 })
		expect({ seen[1].kind, seen[1].width, seen[1].height }):toEqual { "still", 4, 2 }
		expect({ seen[2].width, seen[2].height }):toEqual { 2, 2 }
		expect({ seen[3].kind, seen[3].fps, seen[3].from, seen[3].seconds, seen[3].width }):toEqual {
			"clip",
			10,
			0.5,
			2,
			64,
		}
	end)

	it("refuses requests that cannot be read as asked", function(_, context)
		local still, clip = saved(context)
		local function never(): { Scenario.PixelFrame }
			error("the decoder ran", 0)
		end
		local function refused(path: string, options: Lute.FrameOptions?): string
			return refusal(function()
				Lute.frames.read(path, never, options)
			end)
		end
		expect(refused(clip)):toContain "is not an image; give fps to read a clip"
		expect(refused(clip, { fps = 5 })):toContain "give width and height, or a crop"
		expect(refused(still, { width = 4 })):toContain "both a width and a height"
		expect(refused(still, { from = 1 })):toContain "frames of a clip need fps"
		expect(refused(still, { crop = { x = 3, y = 0, width = 2, height = 2 } })):toContain "leaves the 4x2 image"
		expect(refused(still .. ".missing")):toContain "missing"
	end)

	it("refuses frames that do not match the request", function(_, context)
		local still = saved(context)
		local function giving(frames: { Scenario.PixelFrame }): string
			return refusal(function()
				Lute.frames.read(still, function(): { Scenario.PixelFrame }
					return frames
				end)
			end)
		end
		local good: Scenario.PixelFrame = { width = 4, height = 2, channels = 3, data = buffer.create(24) }
		expect(giving {}):toContain "returned no frame"
		expect(giving { good, good }):toContain "returned 2 frames for the still"
		expect(giving { { width = 2, height = 2, channels = 3, data = buffer.create(12) } }):toContain "is 2x2, expected 4x2"
		expect(giving { { width = 4, height = 2, channels = 3, data = buffer.create(12) } }):toContain "holds 12 values, expected 24"
	end)

	it("reports a decoder command that fails or writes part of a frame", function(_, context)
		local still = saved(context)
		expect(refusal(function()
			Lute.frames.read(still, writing("9", 31, 4))
		end)):toContain "wrote 31 bytes"
		local lute = tostring(process.execPath())
		expect(refusal(function()
			Lute.frames.read(
				still,
				Lute.frames.raw {
					channels = 3,
					argv = function(): { string }
						return { lute, "run", "tests/programs/exit-with.luau", "3" }
					end,
				}
			)
		end)):toContain "failed"
	end)
end)

return nil
