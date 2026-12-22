--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local json = require "@std/json"
local Archive = require "../src/lute/text-metrics-archive"
local Metrics = require "../src/roblox/text-metrics"
local NativeMetrics = require "../src/lute/text-metrics"
local Capture = require "../tools/lib/text-capture"
local Conformance = require "../tools/lib/text-conformance"
local Faces = require "../tools/lib/text-faces"
local Record = require "../tools/lib/text-record"

local CHARACTERS = { " ", "A", "H", "V", "e", "f", "i", ".", "é", "ú", "—", "…", "東", Capture.SEPARATOR }
local LIGATURES = { "ff", ".A", "fi", "ffi" }
local UNITS = { 250, 610, 640, 580, 500, 300, 240, 260, 500, 540, 900, 700, 1000, 700, 570, 840, 510, 790 }
local KERNS = {
	{ "A", "V", -70 },
	{ "V", "A", -70 },
	{ "V", ".", -110 },
	{ " ", "V", -20 },
	{ "e", ".", -31 },
	{ "ff", "e", 7 },
	{ "f", "f", 9 },
	{ "—", "V", -40 },
}
local TEXTS = { "AV Ve fi f. éú ", "  iff AVAV — ▣i V.", "—V .A AV.A effi東A東" }
local FACE = Faces.named "SourceSansPro-Heavy-Normal"

local TOKENS = table.clone(CHARACTERS)
for _, ligature in LIGATURES do
	table.insert(TOKENS, ligature)
end

local function build(change: ((row: Metrics.Row, size: number) -> ())?): Metrics.Face
	local pairs: { { number } }, units: { number } = {}, {}
	for index, kern in KERNS do
		local left, right, adjustment = kern[1], kern[2], kern[3]
		assert(type(adjustment) == "number")
		pairs[index] = { assert(table.find(TOKENS, tostring(left))), assert(table.find(TOKENS, tostring(right))) }
		units[index] = adjustment
	end
	local sizes: { Metrics.Row } = {}
	for size = 1, 100 do
		local scale = 64 * (size + 1) / 1257
		local advances: { number }, adjustments: { number } = {}, {}
		for index, width in UNITS do
			advances[index] = math.round(width * scale)
		end
		for index, adjustment in units do
			adjustments[index] = math.floor(adjustment * scale)
		end
		local row: Metrics.Row = { advances = advances, adjustments = adjustments, height = size }
		if change ~= nil then
			change(row, size)
		end
		sizes[size] = row
	end
	return { tokens = TOKENS, pairs = pairs, sizes = sizes, unit = 1 / 64 }
end

local function joining(tokens: { string }): Metrics.Face
	local sizes: { Metrics.Row } = {}
	for size = 1, 100 do
		local advances: { number } = {}
		for index in tokens do
			advances[index] = 32 * size + 7 * index
		end
		sizes[size] = { advances = advances, adjustments = {}, height = size }
	end
	return { tokens = tokens, pairs = {}, sizes = sizes, unit = 1 / 64 }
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
	local capture = Capture.capture(hostOf(face), CHARACTERS, TEXTS)
	local packed = Archive.pack { face = Record.face(capture, FACE, "9.9.9.9") }
	local decoded, key = NativeMetrics.decode(Archive.open(packed).face())
	expect(key):toBe "rbxasset://fonts/families/SourceSansPro.json/Heavy/Normal"
	return decoded
end

local function indexOf(face: Metrics.Face, token: string): number
	return assert(table.find(face.tokens, token), token)
end

local function adjustmentOf(face: Metrics.Face, left: string, right: string, size: number): number
	local first, second = indexOf(face, left), indexOf(face, right)
	for index, pair in face.pairs do
		if pair[1] == first and pair[2] == second then
			return face.sizes[size].adjustments[index]
		end
	end
	return 0
end

describe("text capture", function()
	it("recovers every ligature, advance, pair adjustment and height from measured bounds alone", function()
		local live = build()
		local face = recorded(live)
		local expected, found = table.clone(TOKENS), table.clone(face.tokens)
		table.sort(expected)
		table.sort(found)
		expect(found):toEqual(expected)
		local truth, read = Metrics.create(live), Metrics.create(face)
		for _, size in { 1, 2, 23, 57, 100 } do
			local row = live.sizes[size]
			for index, token in TOKENS do
				expect(face.sizes[size].advances[indexOf(face, token)]):toBe(row.advances[index])
			end
			expect(face.sizes[size].height):toBe(size)
			for _, left in TOKENS do
				for _, right in TOKENS do
					local text = left .. right
					expect({ text, (read.wrap(text, size, 0)) }):toEqual { text, (truth.wrap(text, size, 0)) }
				end
			end
		end
	end)

	it("measures a pair by itself when its adjustment does not follow the pairs that agree at size 100", function()
		local live = build(function(row: Metrics.Row, size: number)
			if size == 23 then
				row.adjustments[2] -= 3
			end
		end)
		local face = recorded(live)
		expect(adjustmentOf(face, "V", "A", 23)):toBe(live.sizes[23].adjustments[2])
		expect(adjustmentOf(face, "A", "V", 23)):toBe(live.sizes[23].adjustments[1])
	end)

	it("finds no difference between a recorded face and the engine that it came from", function()
		local live = build()
		local face = recorded(live)
		local same = Conformance.compare(hostOf(live), Metrics.create(face), CHARACTERS, TEXTS)
		expect(same.differing):toBe(0)
		expect(same.compared > 20000):toBe(true)
		local changed = build(function(row: Metrics.Row, size: number)
			if size == 57 then
				row.advances[5] += 64
			end
		end)
		local different = Conformance.compare(hostOf(changed), Metrics.create(face), CHARACTERS, TEXTS)
		expect(different.differing > 0):toBe(true)
		expect(different.samples[1].size):toBe(57)
		expect(Conformance.describe(different)):toContain(
			("%d of %d measurements differ from the live engine"):format(different.differing, different.compared)
		)
	end)

	it("replays recorded readings against a model without an engine", function()
		local live = build()
		local capture = Capture.capture(hostOf(live), CHARACTERS, TEXTS)
		local model = Metrics.create(recorded(live))
		local same = Conformance.replay(model, capture.texts, capture.readings)
		expect({ same.compared, same.differing }):toEqual { #TEXTS * 100 * 5, 0 }
		capture.readings[7][4] += 1
		expect(Conformance.replay(model, capture.texts, capture.readings).differing):toBe(1)
	end)

	it("refuses a scaled display and an engine that the text model does not reproduce", function()
		local scaled = Capture.capture(hostOf(build(), 2 / 3), CHARACTERS, TEXTS)
		expect(scaled.displayScale):toBe(1.5)
		expect(function()
			Record.face(scaled, FACE, "9.9.9.9")
		end):toThrow "was measured on a display at scale 1.5"
		local plain = hostOf(build())
		local function padded(wanted: string): Capture.Capture
			return Capture.capture({
				bounds = function(text: string, size: number, limit: number): (number, number)
					local width, height = plain.bounds(text, size, limit)
					return if text == wanted then width + 1 else width, height
				end,
				pause = plain.pause,
			}, CHARACTERS, TEXTS)
		end
		expect(function()
			Record.face(padded "V", FACE, "9.9.9.9")
		end):toThrow '"V" at size 1, limit 0: recorded 1 x 1, native 2 x 1'
		expect(function()
			Record.face(padded(TEXTS[2]), FACE, "9.9.9.9")
		end):toThrow "the text model does not reproduce its own capture"
	end)

	it("refuses input and engines that it cannot measure", function()
		local host = hostOf(build())
		local without = table.clone(CHARACTERS)
		table.remove(without, assert(table.find(without, Capture.SEPARATOR)))
		expect(function()
			Capture.capture(host, without, TEXTS)
		end):toThrow("the capture tokens need the separator " .. Capture.SEPARATOR)
		expect(function()
			Capture.tokenizer(CHARACTERS) "A AZ"
		end):toThrow "a capture text needs a token for every character: A AZ"
		expect(function()
			Capture.displayScale {
				bounds = function(): (number, number)
					return 0, 1
				end,
				pause = function() end,
			}
		end):toThrow "the separator has no width at size 1"
	end)

	it("finds a ligature that only a character before a shorter one completes", function()
		local characters = { " ", "A", "H", "f", "i", "…", Capture.SEPARATOR }
		local joined = table.clone(characters)
		table.insert(joined, "fi")
		table.insert(joined, "ffi")
		local capture = Capture.capture(hostOf(joining(joined)), characters, { "ffi fi" })
		expect(capture.tokens):toEqual(joined)
	end)

	it("refuses an engine with fractional advances, another empty height or a ligature of five characters", function()
		local plain = hostOf(build())
		local function changed(change: (text: string, size: number, width: number) -> (number, number)): Capture.Host
			return {
				bounds = function(text: string, size: number, limit: number): (number, number)
					local width, height = plain.bounds(text, size, limit)
					local wider, taller = change(text, size, width)
					return width + wider, height + taller
				end,
				pause = plain.pause,
			}
		end
		local separators = string.rep(Capture.SEPARATOR, Capture.COPIES * 2)
		expect(function()
			Capture.capture(
				changed(function(text: string, size: number): (number, number)
					return if size == 9 and string.sub(text, 1, #separators) == separators then 1 else 0, 0
				end),
				CHARACTERS,
				TEXTS
			)
		end):toThrow "advances are not whole 1/64 pixels at size 9"
		expect(function()
			Capture.capture(
				changed(function(text: string, size: number): (number, number)
					return 0, if text == "" and size == 9 then 1 else 0
				end),
				CHARACTERS,
				TEXTS
			)
		end):toThrow "an empty text has another height at size 9"
		local characters = { " ", "A", "H", "f", "…", Capture.SEPARATOR }
		local joined = table.clone(characters)
		for length = 2, 5 do
			table.insert(joined, string.rep("f", length))
		end
		expect(function()
			Capture.capture(hostOf(joining(joined)), characters, { "f" })
		end):toThrow "the face joins 5 characters or more"
	end)

	it("measures every pair by itself at two sizes", function()
		local plain = hostOf(build())
		for _, size in { 57, 100 } do
			local capture = Capture.capture({
				bounds = function(text: string, at: number, limit: number): (number, number)
					local width, height = plain.bounds(text, at, limit)
					return if text == "AV" and at == size then width + 1 else width, height
				end,
				pause = plain.pause,
			}, CHARACTERS, TEXTS)
			expect(function()
				Record.face(capture, FACE, "9.9.9.9")
			end):toThrow(`"AV" at size {size}, limit 0`)
		end
	end)

	it("refuses a capture with a missing or malformed part", function()
		local source = json.serialize(json.object {
			displayScale = 1,
			tokens = { "a" },
			heights = { 1 },
			advances = { { 1 } },
			pairs = {},
			kerns = {},
			lone = {},
			texts = { "a" },
			readings = {},
		})
		expect(Record.decode(json.deserialize(source), "one").tokens):toEqual { "a" }
		local changes: { [string]: { key: string, value: string } } = {
			["one holds no displayScale"] = { key = "displayScale", value = [["1"]] },
			["one holds no advances"] = { key = "advances", value = "4" },
			["one holds a malformed row"] = { key = "heights", value = "4" },
			["one holds a value that is not a number"] = { key = "heights", value = [=[["tall"]]=] },
			["one holds a tokens entry that is not text"] = { key = "tokens", value = "[4]" },
		}
		for message, change in changes do
			local root = assert(json.asObject(json.deserialize(source)))
			root[change.key] = json.deserialize(change.value)
			expect(function()
				Record.decode(root, "one")
			end):toThrow(message)
		end
	end)

	it("refuses a face whose borrowed characters came from another weight or from no fallback font", function()
		local function captured(widths: { [string]: number }): Capture.Capture
			local tokens: { string }, advances: { { number } } = {}, {}
			for token, width in widths do
				table.insert(tokens, token)
				table.insert(advances, { width, width * 2 })
			end
			return {
				displayScale = 1,
				tokens = tokens,
				advances = advances,
				heights = {},
				pairs = {},
				kerns = {},
				lone = {},
				texts = {},
				readings = {},
			}
		end
		local function check(name: string, widths: { [string]: number })
			local captures: { [string]: Capture.Capture } = {
				["SourceSansPro-Regular-Normal"] = captured {
					A = 11,
					["◉"] = 21,
					["✓"] = 31,
					["⌫"] = 9,
					["ṽ"] = 41,
					["東"] = 70,
					["→"] = 80,
				},
				["SourceSansPro-SemiBold-Normal"] = captured {
					A = 12,
					["◉"] = 22,
					["✓"] = 32,
					["⌫"] = 9,
					["ṽ"] = 42,
					["東"] = 70,
				},
				["SourceSansPro-Bold-Normal"] = captured {
					A = 13,
					["◉"] = 23,
					["✓"] = 33,
					["⌫"] = 9,
					["ṽ"] = 43,
					["東"] = 70,
				},
				["SourceSansPro-Heavy-Normal"] = captured {
					A = 14,
					["◉"] = 24,
					["✓"] = 34,
					["⌫"] = 44,
					["ṽ"] = 45,
					["東"] = 70,
				},
			}
			captures[name] = captured(widths)
			Record.fallback(captures, Faces.named(name))
		end
		check("Nunito-Medium-Normal", { A = 50, ["◉"] = 21, ["✓"] = 31, ["⌫"] = 51 })
		check("BuilderSans-Heavy-Normal", { A = 50, ["◉"] = 24, ["✓"] = 34, ["⌫"] = 44 })
		check("Nunito-Medium-Normal", { A = 50, ["ṽ"] = 52, ["東"] = 70 })
		check("Guru-Regular-Normal", { A = 50, ["◉"] = 60, ["✓"] = 61, ["⌫"] = 62, ["ṽ"] = 63, ["東"] = 70 })
		check("LegacyArial-Regular-Normal", { A = 50, ["◉"] = 60, ["東"] = 64 })
		expect(function()
			check("BuilderSans-Heavy-Normal", { A = 50, ["◉"] = 24, ["✓"] = 33, ["⌫"] = 44 })
		end):toThrow 'BuilderSans-Heavy-Normal: "✓" was not measured with the fallback font at weight Heavy but with its weight Bold'
		expect(function()
			check("BuilderSans-Heavy-Normal", { A = 50, ["◉"] = 24, ["✓"] = 34, ["⌫"] = 9 })
		end):toThrow '"⌫" was not measured with the fallback font at weight Heavy'
		expect(function()
			check("Nunito-Medium-Normal", { A = 50, ["◉"] = 51, ["✓"] = 31, ["⌫"] = 51 })
		end):toThrow '"◉" was not measured with the fallback font at weight Regular but with another font'
		local unguarded: { [string]: string } = {
			["BuilderSans-Heavy-Normal"] = "ṽ",
			["Guru-Regular-Normal"] = "東",
			["Fondamento-Regular-Normal"] = "→",
		}
		for name, token in unguarded do
			expect(function()
				check(name, { A = 50, [token] = 51 })
			end):toThrow(`{name}: "{token}" was not measured with the fallback font`)
		end
	end)

	it("lists every recorded face and character once, with a character for every sample text", function()
		local seen: { [string]: boolean } = {}
		local split = Capture.tokenizer(Faces.CHARACTERS)
		for _, text in Faces.TEXTS do
			for _, line in string.split(text, "\n") do
				expect(table.concat(split(line))):toBe(line)
			end
		end
		local once: { [string]: boolean } = {}
		for _, character in Faces.CHARACTERS do
			expect(once[character]):toBe(nil)
			once[character] = true
		end
		for _, face in Faces.faces do
			expect(seen[face.name]):toBe(nil)
			seen[face.name] = true
		end
		expect(seen["SourceSansPro-Heavy-Normal"]):toBe(true)
		expect(function()
			Faces.named "SourceSansPro-Black-Normal"
		end):toThrow "unknown text face SourceSansPro-Black-Normal"
	end)
end)

return nil
