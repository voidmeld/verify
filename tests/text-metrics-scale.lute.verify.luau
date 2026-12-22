--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local fs = require "@std/fs"
local Wire = require "../src/lute/wire"
local NativeMetrics = require "../src/lute/text-metrics"
local Archive = require "../src/lute/text-metrics-archive"
local Shape = require "../src/core/shape"
local Metrics = require "../src/roblox/text-metrics"

it("wraps and truncates a long word with linear glyph work", function()
	local reads = 0
	local advances: { number } = setmetatable({}, {
		__index = function()
			reads += 1
			return 1
		end,
	})
	local face: Metrics.Face = {
		tokens = { "a", "…" },
		pairs = {},
		sizes = { { advances = advances, adjustments = {} } },
	}
	local model = Metrics.create(face)
	local word = string.rep("a", 256)
	local width, lines = model.wrap(word, 1, 8)
	expect(width):toBe(8)
	expect(lines):toBe(32)
	expect(model.truncate(word, 1, 8, 1, "SplitWord", false)):toBe(8)
	expect(reads < 2048):toBe(true)
end)

type Sample = {
	pixelScale: number,
	tokens: { string },
	pairs: { { number } },
	rows: { Metrics.Row & { size: number, samples: { { text: string, width: number } } } },
}

local function numbers(value: unknown): { number }
	assert(type(value) == "table")
	local result: { number } = {}
	for _, item in value do
		assert(type(item) == "number")
		table.insert(result, item)
	end
	return result
end
local function decodeSample(value: unknown): Sample
	local root = Shape.record(value, "sample")
	local scale = root.pixelScale
	assert(type(scale) == "number")
	local pairs: { { number } } = {}
	local rawPairs, rawRows = root.pairs, root.rows
	assert(type(rawPairs) == "table" and type(rawRows) == "table")
	for _, pair in rawPairs do
		table.insert(pairs, numbers(pair))
	end
	local rows: { Metrics.Row & { size: number, samples: { { text: string, width: number } } } } = {}
	for _, raw in rawRows do
		local row = Shape.record(raw, "row")
		local size, height, rawSamples = row.size, row.height, row.samples
		assert(type(size) == "number" and type(height) == "number" and type(rawSamples) == "table")
		local samples: { { text: string, width: number } } = {}
		for _, rawEntry in rawSamples do
			local entry = Shape.record(rawEntry, "entry")
			local text, width = entry.text, entry.width
			assert(type(text) == "string" and type(width) == "number")
			table.insert(samples, { text = text, width = width })
		end
		table.insert(rows, {
			advances = numbers(row.advances),
			adjustments = numbers(row.adjustments),
			size = size,
			height = height,
			samples = samples,
		})
	end
	return { pixelScale = scale, tokens = Shape.copyStrings(root.tokens, "tokens"), pairs = pairs, rows = rows }
end
local sample = decodeSample(Wire.parse(fs.readFileToString "tests/fixtures/source-sans-pro-bold.json"))
local faces = Archive.open(fs.readFileToString "src/lute/fixtures/text/metrics.json")

it("SourceSansPro Bold preserves native raster scaling and float32 widths at captured sizes", function()
	for _, row in sample.rows do
		local metrics: Metrics.Row = { advances = row.advances, adjustments = row.adjustments, height = row.height }
		local model = Metrics.create {
			tokens = sample.tokens,
			pairs = sample.pairs,
			sizes = table.create(100, metrics),
			pixelScale = sample.pixelScale,
		}
		for _, entry in row.samples do
			expect(model.width(entry.text, row.size)):toBe(entry.width)
		end
		expect(model.height(row.size)):toBe(row.height)
	end
end)

it("scaled text compares wrap and truncation limits in returned units", function()
	local row: Metrics.Row = { advances = { 3, 3, 3 }, adjustments = {}, height = sample.pixelScale }
	local model = Metrics.create {
		tokens = { "A", " ", utf8.char(0x2026) },
		pairs = {},
		sizes = table.create(100, row),
		pixelScale = sample.pixelScale,
	}
	local width, lines = model.wrap("A A", 1, 3)
	expect(width):toBe(2)
	expect(lines):toBe(2)
	expect(model.truncate("AA AA AA", 1, 8, 1, "AtEnd", false)):toBe(6)
	expect(model.truncate("AA AA AA", 1, 1, 1, "AtEnd", false)):toBe(0)
end)

it("measured symbol bounds preserve their native grid without adding a composable token", function()
	local row: Metrics.Row = { advances = { 15 }, adjustments = {}, height = 13.333333969116211 }
	local model = Metrics.create {
		tokens = { "M" },
		pairs = {},
		sizes = table.create(100, row),
		pixelScale = 2 / 3,
		measurements = { ["◉"] = table.create(100, 11) },
		measurementHeights = table.create(100, 14),
	}
	expect(model.width("M", 14)):toBe(10)
	expect(model.width("◉", 14)):toBe(11)
	expect(model.height(14, 1, nil, "◉")):toBe(14)
	local width, lines = model.wrap("◉", 14, 10)
	expect(width):toBe(11)
	expect(lines):toBe(2)
	expect(model.height(14, lines, nil, "◉")):toBe(28)
	expect(function()
		model.width("M◉", 14)
	end):toThrow "unsupported_text_metrics"
end)

it("shaped run wrapping matches the captured Studio fonts sizes and width boundaries", function()
	local captured =
		Shape.record(Wire.parse(fs.readFileToString "tests/fixtures/text-wrap-746.json"), "wrapping capture")
	local tokens = Shape.copyStrings(captured.tokens, "tokens")
	local rawPairs, rows = captured.pairs, captured.rows
	assert(type(rawPairs) == "table" and type(rows) == "table")
	local pairs: { { number } } = {}
	for _, pair in rawPairs do
		table.insert(pairs, numbers(pair))
	end
	local compared = 0
	for _, raw in rows do
		local row = Shape.record(raw, "font size")
		local size, height, samples = row.size, row.height, row.samples
		assert(type(size) == "number" and type(height) == "number" and type(samples) == "table")
		local measurements: { [string]: { number } } = {}
		for text, width in Shape.record(row.unwrapped, "unwrapped") do
			assert(type(width) == "number")
			measurements[text] = table.create(100, width)
		end
		local metrics: Metrics.Row = {
			advances = numbers(row.advances),
			adjustments = numbers(row.adjustments),
			height = height,
		}
		local model = Metrics.create {
			tokens = tokens,
			pairs = pairs,
			sizes = table.create(100, metrics),
			measurements = measurements,
			rounding = "nearest",
		}
		for _, rawSample in samples do
			local entry = Shape.record(rawSample, "sample")
			local text, limit = entry.text, entry.limit
			assert(type(text) == "string" and type(limit) == "number")
			local bounds = numbers(entry.bounds)
			local width, lines = model.wrap(text, size, limit)
			expect(width):toBe(bounds[1])
			expect(model.height(size, lines)):toBe(bounds[2])
			compared += 1
		end
	end
	expect(compared):toBe(420)
end)

it("a wrapped line is as wide as its rounded positions in the paragraph on engine 0.751", function()
	local model = Metrics.create(NativeMetrics.decode(faces["RobotoMono-Regular-Normal"]()))
	local texts = { "Hello world ", "The quick brown fox jumps over the lazy dog", "  Office staff affiliation  " }
	for _, row in
		{
			{ 1, 8, 37, 24, 16 },
			{ 1, 11, 59, 32, 22 },
			{ 1, 13, 39, 39, 26 },
			{ 2, 14, 63, 62, 70 },
			{ 1, 16, 77, 47, 32 },
			{ 2, 19, 71, 46, 171 },
			{ 3, 20, 133, 125, 60 },
			{ 2, 21, 192, 191, 63 },
			{ 2, 25, 169, 165, 100 },
			{ 2, 26, 63, 62, 234 },
			{ 1, 27, 102, 77, 54 },
			{ 3, 29, 182, 177, 87 },
			{ 1, 30, 100, 84, 60 },
			{ 2, 30, 186, 170, 120 },
			{ 2, 33, 85, 78, 297 },
			{ 1, 34, 105, 95, 68 },
			{ 2, 35, 182, 163, 175 },
			{ 2, 37, 128, 87, 333 },
			{ 1, 41, 181, 114, 82 },
			{ 1, 42, 128, 118, 84 },
		}
	do
		local width, lines = model.wrap(texts[row[1]], row[2], row[3])
		expect({ width, model.height(row[2], lines) }):toEqual { row[4], row[5] }
	end
end)

it("Guru period-prefixed ligatures preserve native kerning and text boundaries", function()
	local face = NativeMetrics.decode(faces["Guru-Regular-Normal"]())
	local model = Metrics.create(face)
	for _, entry in
		{
			{ text = "W.n", width = 110 },
			{ text = "W.m", width = 130.6666717529297 },
			{ text = "W.N", width = 120 },
			{ text = ".n", width = 68 },
			{ text = " .n", width = 88.66667175292969 },
			{ text = "W..n", width = 120.66667175292969 },
			{ text = "W.nW", width = 178.6666717529297 },
			{ text = "W.n W.n ", width = 261.3333435058594 },
		}
	do
		expect(model.width(entry.text, 100)):toBe(entry.width)
	end
end)

it("BuilderSans arrow ligatures retain native spacing around punctuation", function()
	local face = NativeMetrics.decode(faces["BuilderSans-Regular-Normal"]())
	local model = Metrics.create(face)
	for _, row in
		{
			{ text = ",<-", size = 14, width = 11.333333969116211 },
			{ text = "->7", size = 19, width = 18 },
			{ text = "-^/", size = 23, width = 18 },
			{ text = "->>", size = 24, width = 24 },
			{ text = "—.R-", size = 14, width = 22 },
		}
	do
		expect(model.width(row.text, row.size)):toBe(row.width)
	end
end)

it("truncation rounds the combined raster width once at a fractional boundary", function()
	local row: Metrics.Row = { advances = { 4, 2 }, adjustments = {} }
	local model = Metrics.create {
		tokens = { "A", "…" },
		pairs = {},
		sizes = table.create(100, row),
		pixelScale = 2 / 3,
	}
	expect(model.truncate("AAAA", 1, 4, 1, "SplitWord", false)):toBe(4)
	expect(model.truncate("AAAA", 1, 3.9, 1, "SplitWord", false)):toBe(model.width("…", 1))
end)

return nil
