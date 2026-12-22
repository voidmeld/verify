--!strict

local json = require "@std/json"
local Metrics = require "../../src/roblox/text-metrics"
local Capture = require "./text-capture"
local Conformance = require "./text-conformance"
local Faces = require "./text-faces"

export type Capture = Capture.Capture

local function numbers(values: { number }): json.Array
	local result: json.Array = {}
	for _, value in values do
		table.insert(result, value)
	end
	return result
end

local function metrics(capture: Capture.Capture): Metrics.Face
	local pairs: { { number } }, sizes: { Metrics.Row } = {}, {}
	for index, pair in capture.pairs do
		pairs[index] = { pair[1], pair[2] }
	end
	for size = 1, Capture.SIZES do
		local advances: { number }, adjustments: { number } = {}, {}
		for index, widths in capture.advances do
			advances[index] = widths[size]
		end
		for index, pair in capture.pairs do
			adjustments[index] = capture.kerns[pair[3]][size]
		end
		sizes[size] = { advances = advances, adjustments = adjustments, height = capture.heights[size] }
	end
	return { tokens = capture.tokens, pairs = pairs, sizes = sizes, unit = 1 / Capture.COPIES }
end

local function face(capture: Capture.Capture, identity: Faces.Face, engineVersion: string): json.Object
	assert(
		capture.displayScale == 1,
		("%s was measured on a display at scale %s; the text model holds at display scale 1 only"):format(
			identity.name,
			tostring(capture.displayScale)
		)
	)
	local recorded = metrics(capture)
	local model = Metrics.create(recorded)
	for _, comparison in
		{
			Conformance.alone(model, capture),
			Conformance.replay(model, capture.texts, capture.readings),
		}
	do
		assert(
			comparison.differing == 0,
			`{identity.name}: the text model does not reproduce its own capture; {Conformance.describe(comparison)}`
		)
	end
	local tokens: json.Array, pairs: json.Array, sizes: json.Array, swapped: json.Array = {}, {}, {}, {}
	for _, token in identity.swaps do
		table.insert(swapped, token)
	end
	for _, token in recorded.tokens do
		table.insert(tokens, token)
	end
	for _, pair in recorded.pairs do
		table.insert(pairs, numbers(pair))
	end
	for _, row in recorded.sizes do
		table.insert(
			sizes,
			json.object {
				height = row.height,
				advances = numbers(row.advances),
				adjustments = numbers(row.adjustments),
			}
		)
	end
	return json.object {
		engineVersion = engineVersion,
		displayScale = capture.displayScale,
		family = identity.family,
		weight = identity.weight,
		style = identity.style,
		unit = recorded.unit,
		swapped = swapped,
		tokens = tokens,
		pairs = pairs,
		sizes = sizes,
	}
end

local function columns(capture: Capture.Capture): { [string]: string }
	local result: { [string]: string } = {}
	for index, token in capture.tokens do
		result[token] = table.concat(capture.advances[index], " ")
	end
	return result
end

local function fallback(captures: { [string]: Capture.Capture }, identity: Faces.Face)
	local fonts: { [string]: { [string]: string } } = {}
	for _, face in Faces.faces do
		if face.family == Faces.FALLBACK and face.style == identity.style then
			fonts[face.weight] = columns(captures[face.name])
		end
	end
	local weight = if fonts[identity.weight] ~= nil then identity.weight else "Regular"
	local expected = fonts[weight]
	for token, widths in columns(captures[identity.name]) do
		if widths == expected[token] then
			continue
		end
		local owner: string? = if table.find(identity.borrows, token) then "another font" else nil
		for other, font in fonts do
			if font[token] == widths then
				owner = "its weight " .. other
			end
		end
		assert(
			owner == nil,
			`{identity.name}: "{token}" was not measured with the fallback font at weight {weight} but with {owner}; that font was still loading, so capture the face again`
		)
	end
end

local READING_SIZES = { 1, 7, 9, 14, 18, 24, 28, 42, 61, 100 }

local function readings(capture: Capture.Capture): json.Object
	local texts: json.Array, rows: json.Array = {}, {}
	for _, text in capture.texts do
		table.insert(texts, text)
	end
	for _, reading in capture.readings do
		if table.find(READING_SIZES, reading[2]) then
			table.insert(rows, numbers(reading))
		end
	end
	return json.object { texts = texts, readings = rows }
end

type Fields = {
	row: (entry: json.Value) -> { number },
	rows: (key: string) -> { { number } },
	strings: (key: string) -> { string },
}

local function fieldsOf(root: json.Object, label: string): Fields
	local function list(key: string): json.Array
		return assert(json.asArray(root[key]), `{label} holds no {key}`)
	end
	local function row(entry: json.Value): { number }
		local result: { number } = {}
		for _, item in assert(json.asArray(entry), label .. " holds a malformed row") do
			assert(type(item) == "number", label .. " holds a value that is not a number")
			table.insert(result, item)
		end
		return result
	end
	local function rows(key: string): { { number } }
		local result: { { number } } = {}
		for _, entry in list(key) do
			table.insert(result, row(entry))
		end
		return result
	end
	local function strings(key: string): { string }
		local result: { string } = {}
		for _, entry in list(key) do
			assert(type(entry) == "string", `{label} holds a {key} entry that is not text`)
			table.insert(result, entry)
		end
		return result
	end
	return { row = row, rows = rows, strings = strings }
end

local function sample(value: json.Value, label: string): { texts: { string }, readings: { Capture.Reading } }
	local fields = fieldsOf(assert(json.asObject(value), label .. " holds no readings"), label)
	return { texts = fields.strings "texts", readings = fields.rows "readings" }
end

local function decode(value: json.Value, label: string): Capture.Capture
	local root = assert(json.asObject(value), label .. " holds no facts")
	local fields = fieldsOf(root, label)
	local row, rows, strings = fields.row, fields.rows, fields.strings
	local scale = root.displayScale
	assert(type(scale) == "number", label .. " holds no displayScale")
	return {
		displayScale = scale,
		tokens = strings "tokens",
		heights = row(root.heights),
		advances = rows "advances",
		pairs = rows "pairs",
		kerns = rows "kerns",
		lone = rows "lone",
		texts = strings "texts",
		readings = rows "readings",
	}
end

return { metrics = metrics, face = face, fallback = fallback, readings = readings, sample = sample, decode = decode }
