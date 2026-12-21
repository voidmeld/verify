--!strict
--!nolint LocalUnused

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local json = require "@std/json"
local Archive = require "../src/lute/text-metrics-archive"
local Metrics = require "../src/lute/text-metrics"
local Measurements = require "../tools/lib/text-measurements"

local function column(value: number): { json.Value }
	local result: { json.Value } = {}
	for size = 1, 100 do
		result[size] = value + size
	end
	return result
end

local function capture(face: json.Object): json.Object
	local widths = json.object {}
	for text in assert(json.asObject(face.measurements)) do
		if type(text) == "string" then
			widths[text] = column(0.5)
		end
	end
	return json.object { engineVersion = "9.9.9.9", uniformHeights = true, widths = widths, heights = column(2) }
end

describe("text measurement refresh", function()
	local face = Archive.open(fs.readFileToString "src/lute/fixtures/text/metrics.json")["Nunito-Bold-Normal"]()

	it("replaces only the direct measurements, their heights and their engine version", function()
		local refreshed = Measurements.refresh(face, capture(face))
		expect(refreshed.measurementEngineVersion):toBe "9.9.9.9"
		expect(refreshed.engineVersion):toBe(face.engineVersion)
		expect(refreshed.sizes):toBe(face.sizes)
		expect(refreshed.tokens):toBe(face.tokens)
		expect(face.measurementEngineVersion):toBe "0.746.0.7461264"
		local model = Metrics.decode(json.serialize(refreshed))
		local measurements = assert(model.measurements)
		expect(measurements["▣"][14]):toBe(14.5)
		expect(assert(model.measurementHeights)[14]):toBe(16)
		local count = 0
		for _ in measurements do
			count += 1
		end
		expect(count):toBe(28)
	end)

	it("refuses a capture that the face cannot hold", function()
		local mixed = capture(face)
		mixed.uniformHeights = false
		expect(function()
			Measurements.refresh(face, mixed)
		end):toThrow "native heights differ between measured strings at one size"
		local short = capture(face)
		local narrow: { json.Value } = { 1, 2, 3 }
		assert(json.asObject(short.widths))["▣"] = narrow
		expect(function()
			Measurements.refresh(face, short)
		end):toThrow "the capture of ▣ needs 100 sizes"
		local missing = capture(face)
		assert(json.asObject(missing.widths))["▣"] = nil
		expect(function()
			Measurements.refresh(face, missing)
		end):toThrow "the capture of ▣ needs an array"
		local extra = capture(face)
		assert(json.asObject(extra.widths))["?"] = column(1)
		expect(function()
			Measurements.refresh(face, extra)
		end):toThrow "the capture measures an unrecorded string"
		local unnamed = capture(face)
		unnamed.engineVersion = nil
		expect(function()
			Measurements.refresh(face, unnamed)
		end):toThrow "the capture names no engine version"
	end)
end)

return nil
