--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Archive = require "../src/lute/text-metrics-archive"
local Metrics = require "../src/roblox/text-metrics"
local NativeMetrics = require "../src/lute/text-metrics"
local Capture = require "../tools/lib/text-capture"
local Conformance = require "../tools/lib/text-conformance"
local Faces = require "../tools/lib/text-faces"
local Record = require "../tools/lib/text-record"

local TOKENS = { " ", "A", "V", "e", "f", "i", ".", "ff", "fi", "é", "ú", "—", Capture.SEPARATOR }
local UNITS = { 250, 610, 580, 500, 300, 240, 260, 610, 560, 500, 540, 900, 700 }
local KERNS = { { 2, 3, -70 }, { 3, 2, -70 }, { 3, 7, -110 }, { 1, 3, -20 }, { 5, 7, -31 }, { 6, 5, 7 } }
local TEXTS = { "AV Ve fi f. éú ", "  iff AVAV — ▣i V." }
local FACE = Faces.named "SourceSansPro-Heavy-Normal"

local function build(change: ((row: Metrics.Row, size: number) -> ())?): Metrics.Face
	local pairs: { { number } } = {}
	for _, kern in KERNS do
		table.insert(pairs, { kern[1], kern[2] })
	end
	local sizes: { Metrics.Row } = {}
	for size = 1, 100 do
		local scale = (size + 1) / 1257
		local advances: { number }, adjustments: { number } = {}, {}
		for index, units in UNITS do
			advances[index] = math.round(units * scale * 64) / 64
		end
		for index, kern in KERNS do
			adjustments[index] = math.floor(kern[3] * scale * 64) / 64
		end
		local row: Metrics.Row = { advances = advances, adjustments = adjustments, height = size }
		if change ~= nil then
			change(row, size)
		end
		sizes[size] = row
	end
	return { tokens = TOKENS, pairs = pairs, sizes = sizes, rounding = "nearest" }
end

local function hostOf(face: Metrics.Face, scale: number?): Capture.Host
	local model = Metrics.create(face)
	return {
		bounds = function(text: string, size: number, limit: number): (number, number)
			local width, lines = model.wrap(text, size, limit)
			return width * (scale or 1), model.height(size, lines) * (scale or 1)
		end,
		pause = function() end,
	}
end

local function recorded(face: Metrics.Face): Metrics.Face
	local capture = Capture.capture(hostOf(face), TOKENS, TEXTS)
	local packed = Archive.pack { face = Record.face(capture, FACE, "9.9.9.9") }
	local decoded, key = NativeMetrics.decode(Archive.open(packed).face())
	expect(key):toBe "rbxasset://fonts/families/SourceSansPro.json/Heavy/Normal"
	return decoded
end

local function adjustmentOf(face: Metrics.Face, left: number, right: number, size: number): number
	for index, pair in face.pairs do
		if pair[1] == left and pair[2] == right then
			return face.sizes[size].adjustments[index] * (face.unit or 1)
		end
	end
	return 0
end

describe("text capture", function()
	it("recovers every advance, pair adjustment and height from measured bounds alone", function()
		local live = build()
		local face = recorded(live)
		expect(face.tokens):toEqual(TOKENS)
		for size, row in live.sizes do
			for index, advance in row.advances do
				expect(face.sizes[size].advances[index] / 64):toBe(advance)
			end
			expect(face.sizes[size].height):toBe(size)
			for left in TOKENS do
				for right in TOKENS do
					expect(adjustmentOf(face, left, right, size)):toBe(adjustmentOf(live, left, right, size))
				end
			end
		end
	end)

	it("measures a pair by itself when its adjustment does not follow the pairs that agree at size 100", function()
		local live = build(function(row: Metrics.Row, size: number)
			if size == 23 then
				row.adjustments[2] -= 3 / 64
			end
		end)
		local face = recorded(live)
		expect(adjustmentOf(face, 3, 2, 23)):toBe(live.sizes[23].adjustments[2])
		expect(adjustmentOf(face, 2, 3, 23)):toBe(live.sizes[23].adjustments[1])
	end)

	it("finds no difference between a recorded face and the engine that it came from", function()
		local live = build()
		local same = Conformance.compare(hostOf(live), Metrics.create(recorded(live)), TOKENS, TEXTS)
		expect(same.differing):toBe(0)
		expect(same.compared > 20000):toBe(true)
		local changed = build(function(row: Metrics.Row, size: number)
			if size == 57 then
				row.advances[4] += 1
			end
		end)
		local different = Conformance.compare(hostOf(changed), Metrics.create(recorded(live)), TOKENS, TEXTS)
		expect(different.differing > 0):toBe(true)
		expect(different.samples[1].size):toBe(57)
		expect(Conformance.describe(different)):toContain(
			("%d of %d measurements differ from the live engine"):format(different.differing, different.compared)
		)
	end)

	it("replays recorded readings against a model without an engine", function()
		local live = build()
		local capture = Capture.capture(hostOf(live), TOKENS, TEXTS)
		local model = Metrics.create(recorded(live))
		local same = Conformance.replay(model, capture.texts, capture.readings)
		expect({ same.compared, same.differing }):toEqual { #TEXTS * 100 * 5, 0 }
		capture.readings[7][4] += 1
		expect(Conformance.replay(model, capture.texts, capture.readings).differing):toBe(1)
	end)

	it("refuses a scaled display and an engine whose lone tokens are wider than their advance", function()
		local scaled = Capture.capture(hostOf(build(), 2 / 3), TOKENS, TEXTS)
		expect(function()
			Record.face(scaled, FACE, "9.9.9.9")
		end):toThrow "capture on a display at 100% scale"
		local plain = hostOf(build())
		local padded: Capture.Host = {
			bounds = function(text: string, size: number, limit: number): (number, number)
				local width, height = plain.bounds(text, size, limit)
				return if text == "A" then width + 1 else width, height
			end,
			pause = plain.pause,
		}
		expect(function()
			Record.face(Capture.capture(padded, TOKENS, TEXTS), FACE, "9.9.9.9")
		end):toThrow 'lone texts differ from their advances; first "A" at size 1'
	end)

	it("lists every recorded face once with a token for every sample text", function()
		local seen: { [string]: boolean } = {}
		for _, face in Faces.faces do
			expect(seen[face.name]):toBe(nil)
			seen[face.name] = true
			local tokens = Faces.tokens(face)
			local split = Capture.tokenizer(tokens)
			for _, text in Faces.TEXTS do
				for _, line in string.split(text, "\n") do
					expect(table.concat(split(line))):toBe(line)
				end
			end
			local once: { [string]: boolean } = {}
			for _, token in tokens do
				expect(once[token]):toBe(nil)
				once[token] = true
			end
		end
		expect(seen["SourceSansPro-Heavy-Normal"]):toBe(true)
		expect(function()
			Faces.named "SourceSansPro-Black-Normal"
		end):toThrow "unknown text face SourceSansPro-Black-Normal"
	end)
end)

return nil
