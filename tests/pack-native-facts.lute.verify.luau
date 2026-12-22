--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local json = require "@std/json"
local Path = require "@std/path"
local process = require "@std/process"
local Core = require "../src/core"
local Archive = require "../src/lute/text-metrics-archive"
local NativeMetrics = require "../src/lute/text-metrics"
local Faces = require "../tools/lib/text-faces"
local temporary = require "./temporary"

local ARCHIVE = "src/lute/fixtures/text/metrics.json"
local DEVICES = "src/roblox/device-facts.luau"
local READINGS: { [string]: string } = {
	["labels.json"] = "tests/fixtures/text-label-readings.json",
	["devices.json"] = "tests/fixtures/device-readings.json",
}
local TOOL = Path.format(Path.resolve "tools/pack-native-facts.luau")

local function column(share: number): json.Array
	local values: json.Array = {}
	for size = 1, 100 do
		table.insert(values, math.floor(size * share * 64))
	end
	return values
end

local VERSION = assert(
	assert(json.asObject(json.deserialize(fs.readFileToString "tests/fixtures/device-readings.json"))).engineVersion
)

local function captured(scale: number, version: json.Value?, share: number?): string
	local heights: json.Array = {}
	for size = 1, 100 do
		table.insert(heights, size)
	end
	return json.serialize(json.object {
		engineVersion = version or VERSION,
		facts = json.object {
			displayScale = scale,
			tokens = { "a", "…" },
			heights = heights,
			advances = { column(0.5), column(share or 1) },
			pairs = {},
			kerns = {},
			lone = {},
			texts = { "aa" },
			readings = { { 1, 14, 0, 14, 14 } },
		},
	})
end

type Workspace =
	{ root: string, capture: string, pack: () -> process.ProcessResult, read: (path: string) -> json.Value }

local function workspace(context: Core.Context, name: string): Workspace
	local root = temporary(context, name)
	local capture = root .. "/capture"
	for _, path in { "capture/faces", "src/lute/fixtures/text", "src/roblox", "tests/fixtures" } do
		fs.createDirectory(`{root}/{path}`, { makeParents = true })
	end
	for _, path in { DEVICES, "rokit.toml", "stylua.toml" } do
		fs.writeStringToFile(`{root}/{path}`, fs.readFileToString(path))
	end
	for name, path in READINGS do
		fs.writeStringToFile(`{capture}/{name}`, fs.readFileToString(path))
	end
	for _, face in Faces.faces do
		fs.writeStringToFile(`{capture}/faces/{face.name}.json`, captured(1))
	end
	return {
		root = root,
		capture = capture,
		pack = function()
			return process.run({ "lute", "run", TOOL, capture }, { cwd = root })
		end,
		read = function(path: string): json.Value
			return json.deserialize(fs.readFileToString(`{root}/{path}`))
		end,
	}
end

describe("pack-native-facts", function()
	it("writes a whole capture into the repository files", function(_, context)
		local work = workspace(context, "verify-pack-facts")
		local result = work.pack()
		expect(`{result.ok} {result.stderr}`):toBe "true "
		expect(result.stdout):toContain(`wrote {#Faces.faces} text faces to {ARCHIVE}`)
		local packed = Archive.open(fs.readFileToString(`{work.root}/{ARCHIVE}`))
		for _, face in Faces.faces do
			local decoded, key = NativeMetrics.decode(packed[face.name]())
			expect(key):toBe(`{face.family}/{face.weight}/{face.style}`)
			expect(decoded.tokens):toEqual { "a", "…" }
			expect(decoded.sizes[14]):toEqual { advances = { 448, 896 }, adjustments = {}, height = 14 }
		end
		for _, path in READINGS do
			expect(work.read(path)):toEqual(json.deserialize(fs.readFileToString(path)))
		end
		expect(fs.readFileToString(`{work.root}/{DEVICES}`)):toBe(fs.readFileToString(DEVICES))
	end)

	it(
		"writes nothing from an incomplete capture or from one of two scales, engines or fallback fonts",
		function(_, context)
			local work = workspace(context, "verify-pack-refused")
			local last = `{work.capture}/faces/{Faces.faces[#Faces.faces].name}.json`
			local function refused(message: string)
				local result = work.pack()
				expect(result.ok):toBe(false)
				expect(result.stderr .. result.stdout):toContain(message)
				expect(fs.exists(`{work.root}/{ARCHIVE}`)):toBe(false)
				expect(fs.exists(`{work.root}/tests/fixtures/text-readings.json`)):toBe(false)
			end
			fs.writeStringToFile(last, captured(1.5))
			refused "was captured at display scale 1 and"
			fs.writeStringToFile(last, captured(1, "9.9.9.9"))
			refused(`faces/{Faces.faces[#Faces.faces].name}.json from 9.9.9.9; capture every fact from one engine`)
			fs.writeStringToFile(last, captured(1, nil, 1.25))
			refused '"…" was not measured with the fallback font'
			fs.remove(last)
			refused "run tools/capture-native-facts.luau again"
			fs.writeStringToFile(last, captured(1))
			fs.remove(`{work.capture}/devices.json`)
			refused "devices.json"
		end
	)
end)

return nil
