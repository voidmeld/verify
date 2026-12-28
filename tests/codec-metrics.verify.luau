--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Codec = require "../src/codec"

local Luma, Metrics, Audio = Codec.frameLuminance, Codec.pixelMetrics, Codec.audioAlignment

local function paint(width: number, height: number, level: (x: number, y: number) -> number): Codec.LumaPlane
	local luma = buffer.create(width * height)
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			buffer.writeu8(luma, y * width + x, level(x, y))
		end
	end
	return Luma.plane(width, height, luma)
end

local function within(x: number, y: number, left: number, top: number, right: number, bottom: number): boolean
	return x >= left and x <= right and y >= top and y <= bottom
end

local function tone(seconds: number, amplitude: (at: number) -> number, hertz: number): Codec.Audio
	local rate = 8000
	local count = math.floor(seconds * rate)
	local bytes = buffer.create(count * 2)
	for index = 0, count - 1 do
		local at = index / rate
		buffer.writei16(bytes, index * 2, math.round(amplitude(at) * 32767 * math.sin(2 * math.pi * hertz * at)))
	end
	return Audio.pcm(buffer.tostring(bytes), rate)
end

describe("luminance planes", function()
	it("reads a binary PGM and refuses truncated or foreign bytes", function()
		local plane = assert(Luma.parsePgm "P5\n3 2\n255\n\0\1\2\3\4\255")
		expect({ plane.width, plane.height, plane.stride }):toEqual { 3, 2, 3 }
		expect(Luma.at(plane, 2, 1)):toBe(255)
		expect(Luma.at(plane, 99, -5)):toBe(2)
		expect(Luma.parsePgm "P5\n3 2\n255\n\0\1\2\3\4"):toBe(nil)
		expect(Luma.parsePgm "P6\n1 1\n255\n\0\0\0"):toBe(nil)
	end)

	it("converts decoded RGB and RGBA frames and honours a row stride", function()
		local rgb = Luma.fromFrame { width = 2, height = 1, channels = 3, data = { 255, 255, 255, 0, 255, 0 } }
		expect({ Luma.at(rgb, 0, 0), Luma.at(rgb, 1, 0) }):toEqual { 255, 182 }
		local rgba = Luma.fromFrame {
			width = 1,
			height = 1,
			channels = 4,
			data = buffer.fromstring "\255\0\0\9",
		}
		expect(Luma.at(rgba, 0, 0)):toBe(54)
		local padded = Luma.plane(2, 2, buffer.fromstring "\1\2\99\3\4", 3)
		expect(Luma.at(padded, 0, 1)):toBe(3)
		expect(Luma.histogram(padded)[100]):toBe(0)
		expect(function()
			Luma.plane(2, 2, buffer.create(3))
		end):toThrow "expected at least 4"
	end)

	it("averages linear light in a patch, not encoded levels", function()
		local split = paint(2, 2, function(x: number): number
			return if x == 0 then 0 else 255
		end)
		local patch = assert(Luma.patch(split, { x = 1, y = 1 }, 2))
		expect(patch.level):toBe(127.5)
		expect(patch.luminance):toBeNear(0.5, 1e-9)
		expect(Luma.patch(split, { x = 0, y = 0 }, 2)):toBe(nil)
		expect(Luma.quantile(Luma.histogram(split), 0.5)):toBe(0)
		expect(Luma.quantile(Luma.histogram(split), 0.51)):toBe(255)
	end)
end)

describe("pixel metrics", function()
	it("finds the widest value band and compares tonal signatures", function()
		local plane = paint(10, 1, function(x: number): number
			return if x < 7 then 100 else 200
		end)
		local band = Metrics.valueBand(plane, 5)
		expect(band.share):toBeNear(0.7, 1e-9)
		expect(math.abs(band.centre - 100) <= 5):toBe(true)
		local dark = Metrics.signature(
			paint(1, 1, function(): number
				return 0
			end),
			4
		)
		local bright = Metrics.signature(
			paint(1, 1, function(): number
				return 255
			end),
			4
		)
		expect(dark):toEqual { 1, 0, 0, 0 }
		expect(Metrics.signatureDistance(dark, bright)):toBe(192)
		expect(Metrics.signatureDistance(dark, dark)):toBe(0)
	end)

	it("measures patch, text and lit to shadow contrast in linear light", function()
		local halves = paint(40, 20, function(x: number): number
			return if x < 20 then 0 else 255
		end)
		expect(Metrics.patchContrast(halves, { x = 10, y = 10 }, { x = 30, y = 10 }, 4)):toBeNear(21, 1e-9)
		expect(Metrics.patchContrast(halves, { x = 0, y = 0 }, { x = 30, y = 10 }, 4)):toBe(nil)

		local label = paint(40, 20, function(x: number, y: number): number
			return if within(x, y, 15, 9, 24, 10) then 255 else 100
		end)
		local box = { x = 12, y = 7, width = 16, height = 6 }
		expect(Metrics.textContrast(label, box, 255)):toBeNear(1.05 / (Luma.linear(100) + 0.05), 1e-9)
		expect(Metrics.textContrast(label, box, 0)):toBeNear(1, 1e-9)
		expect(Metrics.textContrast(label, { x = 30, y = 7, width = 16, height = 6 }, 255)):toBe(nil)

		local steps = paint(30, 10, function(x: number): number
			return if x < 10 then 255 elseif x < 20 then 188 else 0
		end)
		local lit, half, black = { x = 5, y = 5 }, { x = 15, y = 5 }, { x = 25, y = 5 }
		expect(Metrics.litShadowRatio(steps, lit, half, 4)):toBeNear(1 / Luma.linear(188), 1e-9)
		local readings = Metrics.litShadow(steps, {
			{ surface = "floor", lit = lit, shadow = half },
			{ surface = "floor", lit = lit, shadow = lit },
			{ surface = "wall", lit = lit, shadow = black },
			{ surface = "roof", lit = lit, shadow = { x = 99, y = 5 } },
		}, 4)
		expect(readings.floor.count):toBe(2)
		expect(readings.floor.lowest):toBe(1)
		expect(readings.wall.median > 1000):toBe(true)
		expect(readings.roof):toBe(nil)
	end)

	it("reads detached parts, enclosed patches and openings of a mask", function()
		local mask = paint(60, 40, function(x: number, y: number): number
			if within(x, y, 10, 10, 30, 30) then
				if within(x, y, 13, 13, 17, 16) then
					return 128
				end
				return if within(x, y, 22, 22, 25, 25) then 255 else 0
			end
			return if within(x, y, 36, 15, 39, 18) then 0 else 128
		end)
		local reading = assert(Metrics.silhouette(mask))
		expect(reading.area):toBe(21 * 21 - 5 * 4)
		expect({ reading.detached, reading.gap, reading.enclosed }):toEqual { 1, 5, 16 }
		expect(reading.openings):toEqual { { span = 5, x = 13, y = 13, area = 20 } }

		local whole = assert(Metrics.silhouette(mask, { region = { x = 5, y = 5, width = 28, height = 30 } }))
		expect({ whole.detached, whole.gap }):toEqual { 0, 0 }
		expect(whole.openings[1].x):toBe(13)
		expect(Metrics.silhouette(mask, { region = { x = 10, y = 5, width = 28, height = 30 } })):toBe(nil)
		expect(Metrics.silhouette(paint(8, 8, function(): number
			return 128
		end))):toBe(nil)
	end)

	it("keeps a body patch that reaches the background out of the enclosed count", function()
		local mask = paint(40, 40, function(x: number, y: number): number
			if within(x, y, 25, 15, 31, 20) then
				return 255
			end
			return if within(x, y, 10, 10, 28, 30) then 0 else 128
		end)
		expect(assert(Metrics.silhouette(mask)).enclosed):toBe(0)
	end)

	it("counts opposing luminance swings in the worst second", function()
		local strobe: { number } = {}
		for index = 1, 60 do
			strobe[index] = if (index - 1) // 5 % 2 == 0 then 0.1 else 0.6
		end
		expect(Metrics.flashes(strobe, 30)):toBe(3)
		expect(Metrics.flashes({ 0.1, 0.6, 0.1 }, 30)):toBe(1)
		expect(Metrics.flashes({ 0.1, 0.3, 0.5, 0.7 }, 30)):toBe(0)
		expect(Metrics.flashes({ 0.85, 1, 0.85, 1 }, 30)):toBe(0)
		expect(Metrics.flashes({}, 30)):toBe(0)
	end)
end)

describe("audio alignment", function()
	it("measures level in decibels and refuses a window without samples", function()
		local loud = tone(1, function(): number
			return 1
		end, 1000)
		expect(assert(Audio.level(loud, 0, 1))):toBeNear(-3.01, 0.02)
		expect(Audio.level(loud, 2, 3)):toBe(nil)
		expect(function()
			Audio.pcm("abc", 8000)
		end):toThrow "even"
	end)

	it("finds the shift between a cue sheet and the recording", function()
		local audio = tone(4, function(at: number): number
			return if (at >= 1.3 and at < 1.6) or (at >= 2.8 and at < 3.1) then 0.8 else 0.02
		end, 500)
		local found = assert(Audio.align(audio, { 1, 2.5 }, { reach = 0.5 }))
		expect(found.shift):toBeNear(0.3, 0.021)
		expect(found.heard):toBe(2)
		expect(found.rise > 20):toBe(true)
		expect(assert(Audio.margin(audio, { at = 1.3, seconds = 0.3 }))):toBeNear(32, 1)
		expect(Audio.align(audio, {}, { reach = 0.5 })):toBe(nil)
		expect(Audio.align(audio, { 50 }, { reach = 0.5 })):toBe(nil)
	end)

	it("separates different sounds and not one sound at two volumes", function()
		local low = tone(1, function(): number
			return 0.5
		end, 100)
		local quiet = tone(1, function(): number
			return 0.25
		end, 100)
		local high = tone(1, function(): number
			return 0.5
		end, 3000)
		local span = { at = 0.1, seconds = 0.5 }
		local one, two = assert(Audio.fingerprint(low, span)), assert(Audio.fingerprint(quiet, span))
		expect(Audio.separation(one, two) < 0.5):toBe(true)
		expect(Audio.separation(one, assert(Audio.fingerprint(high, span))) > 3):toBe(true)
		expect(Audio.fingerprint(low, { at = 5, seconds = 1 })):toBe(nil)
	end)
end)

return nil
