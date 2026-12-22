--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Metrics = require "../src/roblox/text-metrics"

type Glyphs = { { token: string, units: number } }

local PIXEL = 64

local function build(glyphs: Glyphs, kerning: { { left: string, right: string, units: number } }?): Metrics.Model
	local tokens: { string }, advances: { number } = {}, {}
	for index, glyph in glyphs do
		tokens[index], advances[index] = glyph.token, glyph.units
	end
	local pairs: { { number } }, adjustments: { number } = {}, {}
	for index, entry in kerning or {} do
		pairs[index] = { assert(table.find(tokens, entry.left)), assert(table.find(tokens, entry.right)) }
		adjustments[index] = entry.units
	end
	local row: Metrics.Row = { advances = advances, adjustments = adjustments, height = 12 }
	return Metrics.create { tokens = tokens, pairs = pairs, sizes = table.create(100, row), unit = 1 / PIXEL }
end

local function whole(pixels: { [string]: number }): Glyphs
	local glyphs: Glyphs = {}
	for token, count in pixels do
		table.insert(glyphs, { token = token, units = count * PIXEL })
	end
	return glyphs
end

local PLAIN = whole { a = 4, b = 4, [" "] = 2, ["-"] = 3, ["…"] = 5, ["東"] = 6, ["京"] = 6, ["〜"] = 6 }

local function bounds(model: Metrics.Model, text: string, limit: number): { number }
	local width, lines = model.wrap(text, 14, limit)
	return { width, lines }
end

describe("simulated text widths", function()
	it("rounds the positions of a line and not its glyphs", function()
		local model = build {
			{ token = "a", units = 0.75 * PIXEL },
			{ token = "…", units = 0 },
			{ token = " ", units = 0.75 * PIXEL },
		}
		expect(bounds(model, "aa", 0)):toEqual { 2, 1 }
		expect(bounds(model, "aaa", 0)):toEqual { 2, 1 }
		expect(bounds(model, "a a a a", 2)):toEqual { 2, 2 }
	end)

	it("continues the positions of a paragraph after a line break", function()
		local model =
			build { { token = "a", units = 1.4 * PIXEL }, { token = "…", units = 0 }, { token = " ", units = 0 } }
		expect(bounds(model, "a", 0)):toEqual { 1, 1 }
		expect(bounds(model, "a\na", 0)):toEqual { 2, 2 }
	end)

	it("kerns and joins only within one script", function()
		local glyphs = whole { [" "] = 2, ["…"] = 5, ['"'] = 3, ["."] = 2, A = 8, V = 8, [".A"] = 7, ["東"] = 6 }
		local model = build(glyphs, {
			{ left = '"', right = "A", units = -PIXEL },
			{ left = "A", right = "V", units = -2 * PIXEL },
			{ left = "V", right = '"', units = -PIXEL },
			{ left = "V", right = "東", units = -PIXEL },
			{ left = '"', right = "東", units = -PIXEL },
		})
		local widths: { [string]: number } = {
			['"A'] = 11,
			['A"A'] = 18,
			AV = 14,
			['V"'] = 10,
			[".A"] = 10,
			["A.A"] = 15,
			["\n.A"] = 10,
			["A\n.A"] = 10,
			["V東"] = 14,
			['V"東'] = 16,
			["東.A"] = 16,
		}
		for text, width in widths do
			expect({ text, bounds(model, text, 0)[1] }):toEqual { text, width }
		end
	end)

	it("counts accented letters as Latin and the signs between them as no script", function()
		local latin: { string } = { "ª", "º", "À", "Ö", "Ø", "ö", "ø", "ʸ", "Ḁ", "ỿ" }
		local neutral: { string } = { "«", "×", "÷", "ʹ", "᷿", "ἀ" }
		local glyphs = whole { ["東"] = 6, ["…"] = 5 }
		local kerning: { { left: string, right: string, units: number } } = {}
		for _, list in { latin, neutral } do
			for _, token in list do
				table.insert(glyphs, { token = token, units = 4 * PIXEL })
				table.insert(kerning, { left = "東", right = token, units = -PIXEL })
			end
		end
		local model = build(glyphs, kerning)
		for _, token in latin do
			expect({ token, bounds(model, "東" .. token, 0)[1] }):toEqual { token, 10 }
		end
		for _, token in neutral do
			expect({ token, bounds(model, "東" .. token, 0)[1] }):toEqual { token, 9 }
		end
	end)

	it("does not kern across a newline", function()
		local model = build({
			{ token = "A", units = 1.4 * PIXEL },
			{ token = "V", units = 1.4 * PIXEL },
			{ token = "…", units = 0 },
		}, { { left = "A", right = "V", units = -PIXEL / 2 } })
		expect(bounds(model, "AV", 0)):toEqual { 2, 1 }
		expect(bounds(model, "A\nV", 0)):toEqual { 2, 2 }
	end)

	it("counts a size as its whole part between 1 and 100", function()
		local sizes: { Metrics.Row } = {}
		for size = 1, 100 do
			sizes[size] = { advances = { size * PIXEL, 0 }, adjustments = {}, height = size }
		end
		local model = Metrics.create { tokens = { "a", "…" }, pairs = {}, sizes = sizes, unit = 1 / PIXEL }
		for _, row in { { 14, 14 }, { 14.99, 14 }, { 0.4, 1 }, { -3, 1 }, { 100.5, 100 }, { 250, 100 } } do
			expect({ row[1], (model.wrap("a", row[1], 0)), model.height(row[1]) }):toEqual { row[1], row[2], row[2] }
		end
	end)

	it("adds up the line heights of a block in the order of the engine", function()
		local row: Metrics.Row = { advances = { 0 }, adjustments = {}, height = 21 }
		local model =
			Metrics.create { tokens = { "…" }, pairs = {}, sizes = table.create(100, row), unit = 1 / PIXEL }
		expect(model.height(14)):toBe(21)
		expect(model.height(14, 3)):toBe(63)
		expect(model.height(14, 12, 1.2)):toBe(298.1999816894531)
		expect(build(PLAIN).height(14, 2, 1.3)):toBe(27.599998474121094)
	end)

	it("refuses a character that no recorded token covers", function()
		local model = build(PLAIN)
		for _, text in { "aé", "a\n é" } do
			expect(function()
				model.wrap(text, 14, 0)
			end):toThrow "unsupported_text_metrics: character U+00E9"
		end
		expect(function()
			build(whole { a = 4 })
		end):toThrow "a text face needs a width for …"
	end)
end)

describe("simulated text wrapping", function()
	it("breaks after spaces and before ideographs, and inside a word only when it must", function()
		local model = build(PLAIN)
		for _, row in
			{
				{ text = "aa bb", limit = 18, bounds = { 18, 1 } },
				{ text = "aa bb", limit = 17, bounds = { 8, 2 } },
				{ text = "aa  bb", limit = 12, bounds = { 8, 2 } },
				{ text = "a-b-a-b", limit = 17, bounds = { 14, 2 } },
				{ text = "a 東京", limit = 13, bounds = { 12, 2 } },
				{ text = "東京a", limit = 13, bounds = { 10, 2 } },
				{ text = "東〜京", limit = 13, bounds = { 12, 2 } },
				{ text = "a東〜", limit = 13, bounds = { 12, 2 } },
				{ text = "aaaa", limit = 9, bounds = { 8, 2 } },
				{ text = "b aaaa", limit = 9, bounds = { 8, 3 } },
				{ text = "aa\n\nb", limit = 9, bounds = { 8, 3 } },
			}
		do
			expect({ row.text, bounds(model, row.text, row.limit) }):toEqual { row.text, row.bounds }
		end
	end)

	it("keeps trailing spaces on the last line while they fit", function()
		local model = build(PLAIN)
		expect(bounds(model, "aa ", 10)):toEqual { 10, 1 }
		expect(bounds(model, "aa ", 9)):toEqual { 8, 1 }
		expect(bounds(model, "  aa", 11)):toEqual { 8, 2 }
		expect(bounds(model, "   ", 5)):toEqual { 6, 1 }
		expect(bounds(model, "a ", 3)):toEqual { 6, 2 }
	end)

	it("trims a space together with the letters behind it that round to no width", function()
		local model = build {
			{ token = "a", units = PIXEL },
			{ token = "i", units = 1 },
			{ token = " ", units = PIXEL },
			{ token = "…", units = 0 },
		}
		expect(bounds(model, "aa i", 3)):toEqual { 3, 1 }
		expect(bounds(model, "aa i ", 3)):toEqual { 2, 1 }
		expect(bounds(model, "aa i a", 3)):toEqual { 2, 2 }
	end)

	it("starts a paragraph with an empty line when its first character does not fit", function()
		local model = build(PLAIN)
		expect(bounds(model, "ab", 3)):toEqual { 4, 3 }
		expect(bounds(model, "a b", 3)):toEqual { 6, 3 }
	end)

	it("never breaks inside a ligature", function()
		local model = build(whole { f = 4, i = 2, fi = 5, [" "] = 2, ["…"] = 5 })
		expect(bounds(model, "ffi", 7)):toEqual { 5, 2 }
		expect(bounds(model, "ffi", 4)):toEqual { 5, 2 }
	end)

	it("reads each glyph a bounded number of times", function()
		local reads = 0
		local advances: { number } = setmetatable({}, {
			__index = function()
				reads += 1
				return PIXEL
			end,
		})
		local row: Metrics.Row = { advances = advances, adjustments = {}, height = 1 }
		local model =
			Metrics.create { tokens = { "a", "…" }, pairs = {}, sizes = table.create(100, row), unit = 1 / PIXEL }
		local word = string.rep("a", 256)
		expect(bounds(model, word, 8)):toEqual { 8, 32 }
		expect(model.truncate(word, 1, 8, 1, "SplitWord", false)):toBe(8)
		expect(reads < 1024):toBe(true)
	end)
end)

describe("simulated text of an unwrapped label", function()
	it("leaves out the last gap of a line when the line fits without it", function()
		local model = build(PLAIN)
		for _, row in
			{
				{ text = "aa bb", limit = 18, width = 18 },
				{ text = "aa bb", limit = 17, width = 16 },
				{ text = "aa bb", limit = 16, width = 16 },
				{ text = "aa bb", limit = 15, width = 18 },
				{ text = "a  b  a", limit = 19, width = 16 },
				{ text = "a  b  a", limit = 15, width = 20 },
				{ text = "aa ", limit = 9, width = 8 },
				{ text = "a a\naa bb", limit = 17, width = 16 },
			}
		do
			expect(`{row.text} {row.limit} {(model.fit(row.text, 14, row.limit))}`):toBe(
				`{row.text} {row.limit} {row.width}`
			)
		end
	end)
end)

describe("simulated text truncation", function()
	it("keeps whole words at the end unless that leaves less than half of the width", function()
		local model = build(PLAIN)
		expect(model.truncate("aa bb ab", 14, 25, 1, "AtEnd", false)):toBe(23)
		expect(model.truncate("aa bb ab", 14, 22, 1, "AtEnd", false)):toBe(13)
		expect(model.truncate("a bbbbbb", 14, 24, 1, "AtEnd", false)):toBe(23)
		expect(model.truncate("a bbbbbb", 14, 5, 1, "AtEnd", false)):toBe(5)
		expect(model.truncate("a bbbbbb", 14, 4, 1, "AtEnd", false)):toBe(0)
	end)

	it("ends a split at the spaces that follow the last whole word", function()
		local model = build(PLAIN)
		expect(model.truncate("aa bb ab", 14, 22, 1, "SplitWord", false)):toBe(19)
		expect(model.truncate("aa  bb", 14, 14, 1, "SplitWord", false)):toBe(12)
	end)

	it("cuts the last visible line and keeps the wrapped lines above it", function()
		local model = build(PLAIN)
		expect(model.truncate("aaaa bb ab ab", 14, 19, 3, "AtEnd", true)):toBe(18)
		expect(model.truncate("aaaa bb ab ab", 14, 19, 1, "AtEnd", true)):toBe(16)
		expect(model.truncate("aa bb aaaa", 14, 20, 1, "SplitWord", true)):toBe(20)
		expect(model.truncate("aa bb aaaa", 14, 20, 1, "AtEnd", true)):toBe(18)
	end)
end)

return nil
