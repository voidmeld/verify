--!strict

local Test = require "./harness"
local constant = require("./brief").constant
local describe, it, expect = Test.describe, Test.it, Test.expect

local FramePixels = require "../src/scenario/pixels"
local Scenario = require "../src/scenario"

local Pixels, Motion = Scenario.pixels, Scenario.motion

local function frame(width: number, height: number, pixel: (x: number, y: number) -> { number }): Scenario.PixelFrame
	local data: { number } = {}
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			for _, value in pixel(x, y) do
				table.insert(data, value)
			end
		end
	end
	return { width = width, height = height, channels = 3, data = data }
end

local function checker(x: number, y: number): { number }
	return if (x + y) % 2 == 0 then { 255, 255, 255 } else { 0, 0, 0 }
end

describe("frame pixel measurements", function()
	it("measures luminance with the sRGB transfer curve and standard weights", function()
		expect(Pixels.luminance(0, 0, 0)):toBe(0)
		expect(Pixels.luminance(255, 255, 255)):toBeNear(1, 1e-9)
		expect(Pixels.luminance(255, 0, 0)):toBeNear(0.2126, 1e-9)
		expect(Pixels.luminance(0, 255, 0)):toBeNear(0.7152, 1e-9)
		expect(Pixels.luminance(128, 128, 128)):toBeNear(0.2158605, 1e-6)
		expect(Pixels.contrastRatio(0, 1)):toBeNear(21, 1e-9)
		expect(Pixels.contrastRatio(1, 0)):toBeNear(21, 1e-9)
		expect(Pixels.chroma(255, 0, 0)):toBe(1)
		expect(Pixels.chroma(90, 90, 90)):toBe(0)
		expect(Pixels.saturation(200, 100, 100)):toBeNear(0.5, 1e-9)
		expect(Pixels.saturation(0, 0, 0)):toBe(0)
	end)

	it("summarizes luma, contrast and colour over a frame", function()
		local board = Pixels.measure(frame(4, 4, checker))
		expect(board.samples):toBe(16)
		expect({ board.luma.min, board.luma.max, board.luma.p05, board.luma.p95 }):toEqual { 0, 1, 0, 1 }
		expect(board.luma.mean):toBeNear(0.5, 1e-9)
		expect(board.contrast.rms):toBeNear(0.5, 1e-9)
		expect(board.contrast.michelson):toBeNear(1, 1e-9)
		expect(board.contrast.ratio):toBeNear(21, 1e-9)
		expect({ board.chroma.mean, board.saturation.max }):toEqual { 0, 0 }

		local flat = Pixels.measure(frame(3, 2, constant { 200, 100, 50 }))
		expect(flat.contrast.rms):toBeNear(0, 1e-9)
		expect(flat.contrast.ratio):toBeNear(1, 1e-9)
		expect(flat.chroma.mean):toBeNear(150 / 255, 1e-9)
		expect(flat.saturation.mean):toBeNear(0.75, 1e-9)
		expect(flat.color.r):toBeNear(200 / 255, 1e-9)
		expect(flat.color.b):toBeNear(50 / 255, 1e-9)

		local black = Pixels.measure(frame(2, 2, constant { 0, 0, 0 }))
		expect({ black.contrast.michelson, black.contrast.ratio }):toEqual { 0, 1 }
	end)

	it("reads a region, a stride and RGBA buffers", function()
		local split = frame(4, 2, function(x: number): { number }
			return if x < 2 then { 255, 255, 255 } else { 0, 0, 0 }
		end)
		expect(Pixels.measure(split, { region = { x = 0, y = 0, width = 2, height = 2 } }).luma.mean):toBeNear(1, 1e-9)
		expect(Pixels.measure(split, { region = { x = 2, y = 0, width = 2, height = 2 } }).luma.max):toBe(0)
		expect(Pixels.measure(split, { stride = 2 }).samples):toBe(2)

		local bytes = buffer.create(2 * 1 * 4)
		for index, value in { 255, 0, 0, 255, 0, 0, 255, 128 } do
			buffer.writeu8(bytes, index - 1, value)
		end
		local measured = Pixels.measure { width = 2, height = 1, channels = 4, data = bytes }
		expect(measured.samples):toBe(2)
		expect(measured.luma.max):toBeNear(0.2126, 1e-9)
		expect(measured.luma.min):toBeNear(0.0722, 1e-9)
		expect(measured.color.r):toBeNear(0.5, 1e-9)
	end)

	it("measures how far two frames differ and counts changes above the caller tolerance", function()
		local before = frame(2, 2, constant { 0, 0, 0 })
		local after = frame(2, 2, function(x: number, y: number): { number }
			return if x == 0 and y == 0 then { 255, 255, 255 } else { 10, 10, 10 }
		end)
		local any = Pixels.difference(before, after)
		expect({ any.samples, any.changed, any.changedFraction }):toEqual { 4, 4, 1 }
		expect(any.max):toBeNear(1, 1e-9)
		local large = Pixels.difference(before, after, { tolerance = 0.1 })
		expect({ large.changed, large.changedFraction }):toEqual { 1, 0.25 }
		expect(Pixels.difference(before, before).mean):toBe(0)
	end)

	it("refuses malformed frames, regions and mismatched comparisons", function()
		local good = frame(2, 2, checker)

		local function unmeasured(subject: Scenario.PixelFrame, options: FramePixels.Options?)
			expect((pcall(Pixels.measure, subject, options))):toBe(false)
		end
		unmeasured { width = 2, height = 2, channels = 3, data = { 1, 2, 3 } }
		unmeasured { width = 1, height = 1, channels = 2, data = { 1, 2 } }
		unmeasured { width = 1, height = 1, channels = 3, data = { 1, 2, 300 } }
		unmeasured(good, { region = { x = 1, y = 0, width = 2, height = 2 } })
		unmeasured(good, { stride = 0 })
		expect((pcall(Pixels.difference, good, frame(4, 1, checker), nil))):toBe(false)
		local negative: FramePixels.DifferenceOptions = { tolerance = -1 }
		expect((pcall(Pixels.difference, good, good, negative))):toBe(false)
	end)
end)

local function at(time: number, x: number, y: number, z: number): Scenario.MotionSample
	return { time = time, position = { X = x, Y = y, Z = z } }
end

describe("clip motion measurements", function()
	it("measures the range, path and displacement of sampled positions", function()
		local range = Motion.range {
			{ X = 0, Y = 0, Z = 0 },
			{ X = 3, Y = 0, Z = 4 },
			{ X = 3, Y = 2, Z = 4 },
			{ X = 0, Y = 0, Z = 0 },
		}
		expect(range.samples):toBe(4)
		expect(range.extent):toEqual { X = 3, Y = 2, Z = 4 }
		expect(range.min):toEqual { X = 0, Y = 0, Z = 0 }
		expect(range.travel):toBeNear(5 + 2 + math.sqrt(29), 1e-9)
		expect(range.displacement):toBe(0)
		expect(Motion.range({}).travel):toBe(0)
		expect(Motion.span { 30, -15, 10 }):toEqual { samples = 3, min = -15, max = 30, range = 45 }
		expect(Motion.span({}).range):toBe(0)
	end)

	it("reports zero acceleration and jerk for constant velocity and nonzero jerk for a jolt", function()
		local steady: { Scenario.MotionSample } = {}
		for step = 0, 5 do
			table.insert(steady, at(step * 0.1, step * 0.2, 0, 0))
		end
		local smooth = Motion.smoothness(steady)
		expect({ smooth.samples, smooth.speed.samples, smooth.acceleration.samples, smooth.jerk.samples }):toEqual {
			6,
			5,
			4,
			3,
		}
		expect(smooth.duration):toBeNear(0.5, 1e-9)
		expect(smooth.speed.mean):toBeNear(2, 1e-9)
		expect(smooth.acceleration.max):toBeNear(0, 1e-9)
		expect(smooth.jerk.rms):toBeNear(0, 1e-9)

		local jolted = table.clone(steady)
		jolted[4] = at(0.3, 1.2, 0, 0)
		local rough = Motion.smoothness(jolted)
		expect(rough.speed.max):toBeNear(8, 1e-9)
		expect(rough.jerk.max > 1000):toBe(true)
		expect(rough.jerk.rms <= rough.jerk.max):toBe(true)

		local uneven = Motion.smoothness { at(0, 0, 0, 0), at(0.1, 1, 0, 0), at(0.4, 4, 0, 0) }
		expect(uneven.acceleration.max):toBeNear(0, 1e-9)
		expect(Motion.smoothness({ at(0, 1, 1, 1) }).speed.samples):toBe(0)
		expect((pcall(Motion.smoothness, { at(0, 0, 0, 0), at(0, 1, 0, 0) }))):toBe(false)
	end)

	it("sums horizontal travel only while a foot stays planted", function()
		local function foot(time: number, x: number, y: number, planted: boolean): Scenario.MotionContact
			return { time = time, position = { X = x, Y = y, Z = 0 }, planted = planted }
		end
		local slide = Motion.footSlide {
			foot(0.0, 0, 0, true),
			foot(0.1, 0.02, 0, true),
			foot(0.2, 0.05, 0.01, true),
			foot(0.3, 1, 0.5, false),
			foot(0.4, 2, 0, true),
			foot(0.5, 2.01, 0, true),
			foot(0.6, 3, 0.5, false),
		}
		expect({ slide.samples, slide.plantedSamples, slide.contacts }):toEqual { 7, 5, 2 }
		expect(slide.slide):toBeNear(0.06, 1e-9)
		expect(slide.maxContactSlide):toBeNear(0.05, 1e-9)
		expect(slide.maxStep):toBeNear(0.03, 1e-9)
		expect(slide.plantedSeconds):toBeNear(0.3, 1e-9)
		expect(slide.lift):toBeNear(0.01, 1e-9)
		expect(Motion.footSlide({ foot(0, 0, 0, false), foot(1, 5, 0, false) }).slide):toBe(0)
		expect((pcall(Motion.footSlide, { foot(1, 0, 0, true), foot(0.5, 0, 0, true) }))):toBe(false)
	end)
end)

return nil
