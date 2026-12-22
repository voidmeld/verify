--!strict

local fs = require "@std/fs"
local json = require "@std/json"
local process = require "@std/process"
local Archive = require "../src/lute/text-metrics-archive"
local DeviceFacts = require "../src/roblox/device-facts"
local DeviceRecord = require "./lib/device-record"
local Faces = require "./lib/text-faces"
local TextRecord = require "./lib/text-record"
local Values = require "../src/roblox/ui-values"

local ARCHIVE = "src/lute/fixtures/text/metrics.json"
local DEVICES = "src/roblox/device-facts.luau"
local FIXTURES = "tests/fixtures/"

local directory = process.args[2]
assert(directory and #process.args == 2, "usage: lute run tools/pack-native-facts.luau <capture-directory>")

local function read(path: string): json.Object
	return assert(
		json.asObject(json.deserialize(fs.readFileToString(directory .. "/" .. path))),
		path .. " is not a capture"
	)
end

local function versionOf(capture: json.Object, path: string): string
	local version = Values.string(capture.engineVersion)
	assert(version ~= "", path .. " names no engine version")
	return version
end

local faces: { [string]: json.Object } = {}
local readings: json.Object = json.object {}
local count = 0
for _, face in Faces.faces do
	local path = `faces/{face.name}.json`
	assert(
		fs.exists(directory .. "/" .. path),
		`the capture holds no {path}; run tools/capture-native-facts.luau again`
	)
	local capture = read(path)
	local facts = TextRecord.decode(capture.facts, face.name)
	faces[face.name] = TextRecord.face(facts, face, versionOf(capture, path))
	readings[face.name] = TextRecord.readings(facts)
	count += 1
end
local labels = read "labels.json"
versionOf(labels, "labels.json")
local labelled = #assert(json.asArray(labels.facts), "labels.json holds no label readings")

local devices = read "devices.json"
local version = versionOf(devices, "devices.json")
local client = assert(json.asObject(devices.client), "devices.json holds no client readings")
local profiles: { [string]: DeviceFacts.Profile } = {}
local ids = DeviceRecord.names(client)
assert(#ids > 0, "devices.json holds no device")
for _, id in ids do
	profiles[id] = DeviceRecord.profile(id, assert(json.asObject(client[id])))
end

local archive = Archive.pack(faces)
local source = DeviceRecord.source(profiles, version, fs.readFileToString(DEVICES))

fs.writeStringToFile(ARCHIVE, archive)
fs.writeStringToFile(FIXTURES .. "text-readings.json", json.serialize(readings))
print(("wrote %d text faces to %s"):format(count, ARCHIVE))
fs.writeStringToFile(FIXTURES .. "text-label-readings.json", json.serialize(labels))
print(("wrote %d label readings"):format(labelled))
fs.writeStringToFile(DEVICES, source)
fs.writeStringToFile(FIXTURES .. "device-readings.json", json.serialize(devices))
local formatted = process.run { "stylua", DEVICES }
assert(formatted.ok, formatted.stderr)
print(("wrote %d devices from engine %s to %s"):format(#ids, version, DEVICES))
