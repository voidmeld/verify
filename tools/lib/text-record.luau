--!strict

local json = require "@std/json"
local Capture = require "./text-capture"
local Faces = require "./text-faces"

local function numbers(values: { number }): json.Array
	local result: json.Array = {}
	for _, value in values do
		table.insert(result, value)
	end
	return result
end

local function face(capture: Capture.Capture, identity: Faces.Face, engineVersion: string): json.Object
	assert(
		capture.pixelScale == 1,
		("%s was measured on a display whose text grid is %s pixels; capture on a display at 100%% scale"):format(
			identity.name,
			tostring(capture.pixelScale)
		)
	)
	if #capture.lone > 0 then
		local first = capture.lone[1]
		local text = capture.tokens[first[3]] .. (if first[4] == nil then "" else capture.tokens[first[4]])
		error(
			("%s: %d lone texts differ from their advances; first %q at size %d is %d wide"):format(
				identity.name,
				#capture.lone,
				text,
				first[1],
				first[2]
			),
			0
		)
	end
	local tokens: json.Array = {}
	for _, token in capture.tokens do
		table.insert(tokens, token)
	end
	local pairs: json.Array = {}
	for _, pair in capture.pairs do
		table.insert(pairs, numbers { pair[1], pair[2] })
	end
	local sizes: json.Array = {}
	for size = 1, Capture.SIZES do
		local advances: json.Array, adjustments: json.Array = {}, {}
		for _, widths in capture.advances do
			table.insert(advances, widths[size])
		end
		for _, pair in capture.pairs do
			table.insert(adjustments, capture.kerns[pair[3]][size])
		end
		table.insert(
			sizes,
			json.object { height = capture.heights[size], advances = advances, adjustments = adjustments }
		)
	end
	return json.object {
		engineVersion = engineVersion,
		family = identity.family,
		weight = identity.weight,
		style = identity.style,
		unit = 1 / Capture.COPIES,
		rounding = "nearest",
		tokens = tokens,
		pairs = pairs,
		sizes = sizes,
	}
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

local function decode(value: json.Value, label: string): Capture.Capture
	local root = assert(json.asObject(value), label .. " holds no facts")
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
	local scale = root.pixelScale
	assert(type(scale) == "number", label .. " holds no pixelScale")
	return {
		pixelScale = scale,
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

return { face = face, readings = readings, decode = decode }
