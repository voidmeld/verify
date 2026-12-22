--!strict

local Metrics = require "../../src/roblox/text-metrics"
local Capture = require "./text-capture"

export type Model = Metrics.Model
export type Difference = {
	text: string,
	size: number,
	limit: number,
	recorded: { number },
	native: { number },
}
export type Comparison = { compared: number, differing: number, samples: { Difference } }
export type Random = (low: number, high: number) -> number

local RANDOM_TEXTS = 60
local PRINTABLE = 95
local LONGEST = 60
local SHARES = { 0.2, 0.37, 0.5, 0.83 }
local PAIR_SIZES = { 7, 14, 24, 57, 100 }
local PAIR_GROUP = 32
local SAMPLES = 20

local function generator(seed: number): Random
	local state = seed
	return function(low: number, high: number): number
		state = (state * 48271) % 2147483647
		return low + state % (high - low + 1)
	end
end

local function record(result: Comparison, model: Model, text: string, size: number, limit: number, x: number, y: number)
	local width, lines = model.wrap(text, size, limit)
	local height = model.height(size, lines)
	result.compared += 1
	if width == x and height == y then
		return
	end
	result.differing += 1
	if #result.samples < SAMPLES then
		table.insert(
			result.samples,
			{ text = text, size = size, limit = limit, recorded = { width, height }, native = { x, y } }
		)
	end
end

local function compare(host: Capture.Host, model: Model, tokens: { string }, texts: { string }): Comparison
	local result: Comparison = { compared = 0, differing = 0, samples = {} }
	local function check(text: string, size: number, limit: number): number
		local x, y = host.bounds(text, size, limit)
		host.pause()
		record(result, model, text, size, limit, x, y)
		return x
	end
	local random = generator(527)
	local strings = table.clone(texts)
	for text = 1, RANDOM_TEXTS do
		local parts: { string } = {}
		local pool = if text % 2 == 0 then #tokens else math.min(PRINTABLE, #tokens)
		for index = 1, random(1, LONGEST) do
			parts[index] = if random(1, 6) == 1 then " " else tokens[random(1, pool)]
		end
		table.insert(strings, table.concat(parts))
	end
	for size = 1, Capture.SIZES do
		check("", size, 0)
		for _, token in tokens do
			check(token, size, 0)
		end
		for _, text in strings do
			local full = check(text, size, 0)
			for _, share in SHARES do
				check(text, size, math.max(1, math.floor(full * share)))
			end
		end
	end
	for _, left in tokens do
		for start = 1, #tokens, PAIR_GROUP do
			local parts: { string } = {}
			for index = start, math.min(start + PAIR_GROUP - 1, #tokens) do
				table.insert(parts, left .. tokens[index] .. Capture.SEPARATOR)
			end
			local text = table.concat(parts)
			for _, size in PAIR_SIZES do
				check(text, size, 0)
			end
		end
	end
	return result
end

local function replay(model: Model, texts: { string }, readings: { Capture.Reading }): Comparison
	local result: Comparison = { compared = 0, differing = 0, samples = {} }
	for _, reading in readings do
		record(result, model, texts[reading[1]], reading[2], reading[3], reading[4], reading[5])
	end
	return result
end

local function alone(model: Model, capture: Capture.Capture): Comparison
	local result: Comparison = { compared = 0, differing = 0, samples = {} }
	local apart: { [string]: number } = {}
	for _, entry in capture.lone do
		apart[table.concat(table.move(entry, 3, #entry, 1, {}), " ") .. " at " .. entry[1]] = entry[2]
	end
	local function check(indices: { number }, size: number, units: number)
		local parts: { string } = {}
		for _, index in indices do
			table.insert(parts, capture.tokens[index])
		end
		local measured = apart[table.concat(indices, " ") .. " at " .. size] or math.round(units / Capture.COPIES)
		record(result, model, table.concat(parts), size, 0, measured, capture.heights[size])
	end
	for index, widths in capture.advances do
		for size, units in widths do
			check({ index }, size, units)
		end
	end
	for _, pair in capture.pairs do
		for _, size in Capture.EDGES do
			local first, second = capture.advances[pair[1]][size], capture.advances[pair[2]][size]
			check({ pair[1], pair[2] }, size, first + second + capture.kerns[pair[3]][size])
		end
	end
	return result
end

local function describe(comparison: Comparison): string
	local lines = {
		("%d of %d measurements differ from the live engine"):format(comparison.differing, comparison.compared),
	}
	for _, sample in comparison.samples do
		table.insert(
			lines,
			("  %q at size %d, limit %s: recorded %s x %s, native %s x %s"):format(
				sample.text,
				sample.size,
				tostring(sample.limit),
				tostring(sample.recorded[1]),
				tostring(sample.recorded[2]),
				tostring(sample.native[1]),
				tostring(sample.native[2])
			)
		)
	end
	return table.concat(lines, "\n")
end

return { compare = compare, replay = replay, alone = alone, describe = describe }
