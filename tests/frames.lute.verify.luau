--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local Core = require "../src/core"
local Lute = require "../src/lute"
local Scenario = require "../src/scenario"
local temporary = require "./temporary"

local LUTE = tostring(process.execPath())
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
			return { LUTE, "run", "tests/programs/raw-frames.luau", output, tostring(size), values }
		end,
	}
end

local function solid(width: number, height: number): Scenario.PixelFrame
	return { width = width, height = height, channels = 3, data = buffer.create(width * height * 3) }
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
			local count = math.max(1, (request.fps or 0) * (request.seconds or 0))
			return table.create(count, solid(request.width, request.height))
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
		local function refused(reason: string, path: string, options: Lute.FrameOptions?)
			throws(reason, Lute.frames.read, path, never, options)
		end
		refused("is not an image; give fps to read a clip", clip)
		refused("give width and height, or a crop", clip, { fps = 5 })
		refused("both a width and a height", still, { width = 4 })
		refused("frames of a clip need fps", still, { from = 1 })
		refused("leaves the 4x2 image", still, { crop = { x = 3, y = 0, width = 2, height = 2 } })
		refused("leaves the 4x2 image", still, { crop = { x = 0, y = 1, width = 2, height = 2 } })
		refused("missing", still .. ".missing")
	end)

	it("refuses frames that do not match the request", function(_, context)
		local still = saved(context)
		local function giving(reason: string, frames: { Scenario.PixelFrame })
			throws(reason, Lute.frames.read, still, constant(frames), nil)
		end
		local good = solid(4, 2)
		giving("returned no frame", {})
		giving("returned 2 frames for the still", { good, good })
		giving("is 2x2, expected 4x2", { solid(2, 2) })
		giving("holds 12 values, expected 24", { { width = 4, height = 2, channels = 3, data = buffer.create(12) } })
	end)

	it("refuses a clip with another number of frames than its rate and length give", function(_, context)
		local _, clip = saved(context)
		local function reading(count: number, seconds: number?): () -> ()
			return function()
				local decoder = constant(table.create(count, solid(2, 2)))
				local frames = Lute.frames.read(clip, decoder, { fps = 10, seconds = seconds, width = 2, height = 2 })
				expect(#frames):toBe(count)
			end
		end
		for _, count in { 1, 98, 102, 400 } do
			throws(
				("returned %d frames for 10 seconds of %s at 10 fps, expected 100"):format(count, clip),
				reading(count, 10)
			)
		end
		for _, count in { 99, 100, 101 } do
			reading(count, 10)()
		end
		reading(1, nil)()
	end)

	it("limits the time of a decoder command and removes what it wrote", function(_, context)
		local still = saved(context)
		local outputs: { string } = {}
		local function refused(reason: string, seconds: number?, program: string, ...: string)
			local rest = { ... }
			local decoder = Lute.frames.raw {
				channels = 4,
				seconds = seconds,
				argv = function(_: Lute.FrameRequest, output: string): { string }
					table.insert(outputs, output)
					return { LUTE, "run", "tests/programs/" .. program, output, table.unpack(rest) }
				end,
			}
			throws(reason, Lute.frames.read, still, decoder, nil)
		end
		refused("did not finish in 1 seconds", 1, "late-marker.luau", "20")
		refused("wrote 0 bytes", nil, "raw-frames.luau", "32", "-")
		expect(#outputs):toBe(2)
		for _, output in outputs do
			expect(fs.exists(assert((output:match "^(.*)/[^/]+$")))):toBe(false)
		end
	end)

	it("reports a decoder command that fails or writes part of a frame", function(_, context)
		local still = saved(context)
		throws("wrote 31 bytes", Lute.frames.read, still, writing("9", 31, 4), nil)
		local failing = constant { LUTE, "run", "tests/programs/exit-with.luau", "3" }
		throws("failed", Lute.frames.read, still, Lute.frames.raw { channels = 3, argv = failing }, nil)
	end)

	it("infers dimensions automatically for JPEG stills", function(_, context)
		local root = temporary(context, "verify-frame-jpeg")
		local path = root .. "/still.jpg"
		local sof = string.pack(">BBHBHHB", 0xFF, 0xC0, 11, 8, 2, 4, 1) .. "\1\17\0"
		fs.writeStringToFile(path, "\255\216" .. sof .. "\255\217")
		local frames = Lute.frames.read(path, writing("255", 4 * 2 * 4, 4))
		expect(#frames):toBe(1)
		expect({ frames[1].width, frames[1].height }):toEqual { 4, 2 }
	end)
end)

return nil
