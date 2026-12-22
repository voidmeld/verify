--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local fs = require "@std/fs"
local json = require "@std/json"
local Archive = require "../src/lute/text-metrics-archive"
local NativeMetrics = require "../src/lute/text-metrics"
local Metrics = require "../src/roblox/text-metrics"
local Conformance = require "../tools/lib/text-conformance"
local Faces = require "../tools/lib/text-faces"
local Record = require "../tools/lib/text-record"
local Wire = require "../src/lute/wire"

local LEADING = {
	{ text = '"A', size = 100, width = 82 },
	{ text = "%T", size = 100, width = 108 },
	{ text = "/Y", size = 100, width = 79 },
	{ text = "7p", size = 100, width = 87 },
	{ text = "(“——★★★\n“A”", size = 81, width = 316 },
	{ text = "1'LT.\n“A”", size = 25, width = 35 },
	{ text = "“quoted” end ", size = 45, width = 229 },
	{ text = '(速度制限 "T', size = 81, width = 320 },
}

it("holds every listed face and replays every reading that Studio gave for it", function()
	local recorded = Archive.open(fs.readFileToString "src/lute/fixtures/text/metrics.json")
	local readings = assert(json.asObject(json.deserialize(fs.readFileToString "tests/fixtures/text-readings.json")))
	local names: { [string]: string } = {}
	for _, listed in Faces.faces do
		names[listed.name] = listed.name
		local face, key = NativeMetrics.decode(recorded[listed.name]())
		expect(key):toBe(`{listed.family}/{listed.weight}/{listed.style}`)
		local sample = Record.sample(readings[listed.name], listed.name)
		local replayed = Conformance.replay(Metrics.create(face), sample.texts, sample.readings)
		expect(replayed.compared):toBe(#Faces.TEXTS * 50)
		expect(`{listed.name} {replayed.differing}`):toBe(`{listed.name} 0`)
	end
	for name in recorded do
		expect(names[name]):toBe(name)
	end
end)

it("shapes a leading quote, a digit and a symbol apart from the word that follows", function()
	local recorded = Archive.open(fs.readFileToString "src/lute/fixtures/text/metrics.json")
	local model = Metrics.create(NativeMetrics.decode(recorded["BuilderSans-Regular-Normal"]()))
	for _, row in LEADING do
		expect(`{row.text} {(model.wrap(row.text, row.size, 0))}`):toBe(`{row.text} {row.width}`)
	end
end)

local function capture(): json.Object
	return assert(json.asObject(json.deserialize [=[{
		"family":"rbxasset://fonts/families/Test.json","weight":"Regular","style":"Normal",
		"engineVersion":"captured","displayScale":1,"unit":0.015625,
		"tokens":["A","é"],"pairs":[[1,2],[2,1]],
		"sizes":[
			{"height":1.25,"advances":[1.5,1.5],"adjustments":[-0.015625,0]},
			{"height":2.5,"advances":[3,3],"adjustments":[-0.03125,0]}
		]
	}]=]))
end

it("shares identical columns and faces while preserving metadata", function()
	local original = capture()
	local packed = Archive.pack { first = original, second = original }
	local root = assert(json.asObject(json.deserialize(packed)))
	local single = assert(json.asObject(json.deserialize(Archive.pack { first = original })))
	expect(#assert(json.asArray(root.vectors))):toBe(#assert(json.asArray(single.vectors)))
	local faces = Archive.open(packed)
	for _, name in { "first", "second" } do
		expect(Wire.parse(json.serialize(faces[name]()))):toEqual(Wire.parse(json.serialize(original)))
	end
end)

it("decodes raw capture JSON and archived rows into the same face and key", function()
	local original = capture()
	local rows = assert(json.asArray(original.sizes))
	local sizes: json.Array = {}
	for index = 1, 100 do
		table.insert(sizes, rows[(index - 1) % #rows + 1])
	end
	original.sizes = sizes
	local before, beforeKey = NativeMetrics.decode(json.serialize(original))
	local after, afterKey = NativeMetrics.decode(Archive.open(Archive.pack { captured = original }).captured())
	expect(after):toEqual(before)
	expect(afterKey):toBe(beforeKey)
end)

it("rejects missing fractional and out-of-range vector references and truncated columns", function()
	local packed = Archive.pack { first = capture() }
	for _, reference in { 0, 0.5, 10000 } do
		local root = assert(json.asObject(json.deserialize(packed)))
		local faces = assert(json.asObject(root.faces))
		assert(json.asObject(faces.first)).tokens = reference
		expect(pcall(function()
			Archive.open(json.serialize(root)).first()
		end)):toBe(false)
	end
	local root = assert(json.asObject(json.deserialize(packed)))
	local vectors = assert(json.asArray(root.vectors))
	local truncated: json.Array = { 1 }
	vectors[1] = truncated
	expect(pcall(function()
		Archive.open(json.serialize(root)).first()
	end)):toBe(false)
end)

return nil
