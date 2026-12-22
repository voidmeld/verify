--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local json = require "@std/json"
local Lute = require "../src/lute"
local StudioReply = require "../src/lute/studio-reply"
local Roblox = require "../src/roblox"
local DeviceFacts = require "../src/roblox/device-facts"
local Facts = require "../tools/lib/native-facts"
local Record = require "../tools/lib/device-record"
local TextRecord = require "../tools/lib/text-record"
local Faces = require "../tools/lib/text-faces"
local Labels = require "./fixtures/text-label-cases"

type Reply = { ok: boolean, text: string?, detail: string? }

local ROOT = ".lute/tmp/verify-native-facts"
local MONO = Faces.named "RobotoMono-Regular-Normal"
local TOKENS = { " ", "A", "V", "l", ".", "▣", "◉" }
local LABELS: { Labels.Case } = {
	{ family = "BuilderSans", size = 16, text = "AAAA AVAV", width = 40, height = 40, wrapped = true },
	{ family = "BuilderSans", size = 16, text = "AAAA AVAV", width = 40, height = 20, truncate = "AtEnd" },
	{ family = "BuilderSans", size = 14, text = "Wrapped text", width = 60, height = 50, service = true },
}

type Rehearsal = { session: Facts.Session, calls: { string } }

local function rehearse(own: (() -> ()) -> (), recorded: json.Object?): Rehearsal
	if fs.exists(ROOT) then
		fs.removeDirectory(ROOT, { recursive = true })
	end
	fs.createDirectory(ROOT, { makeParents = true })
	fs.writeStringToFile(
		ROOT .. "/place.project.json",
		Lute.encode {
			name = "NativeFacts",
			tree = {
				["$className"] = "DataModel",
				ReplicatedStorage = {
					["$className"] = "ReplicatedStorage",
					[Facts.ROOT] = {
						["$className"] = "Folder",
						src = {
							["$className"] = "Folder",
							core = { ["$path"] = "../../../src/core" },
							roblox = {
								["$className"] = "Folder",
								["text-metrics"] = { ["$path"] = "../../../src/roblox/text-metrics.luau" },
							},
						},
						[".lute"] = {
							["$className"] = "Folder",
							tmp = {
								["$className"] = "Folder",
								["native-facts"] = {
									["$className"] = "Folder",
									[MONO.name] = { ["$path"] = "recorded.luau" },
								},
							},
						},
						tools = {
							["$className"] = "Folder",
							lib = {
								["$className"] = "Folder",
								["text-capture"] = { ["$path"] = "../../../tools/lib/text-capture.luau" },
								["text-conformance"] = { ["$path"] = "../../../tools/lib/text-conformance.luau" },
							},
						},
					},
				},
			},
		}
	)
	fs.writeStringToFile(
		ROOT .. "/recorded.luau",
		"return " .. string.format("%q", json.serialize(recorded or json.object {}))
	)
	local roots: { Roblox.Instance } = {}
	local booted: Roblox.PlaceRuntime? = nil
	local bridge = Lute.fixture.bridge(nil, {
		layout = {
			screenArea = function(screen: Roblox.Instance)
				return assert(booted).screenArea(screen)
			end,
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 800, Y = 600 }
			end,
		},
	})
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	local cache = Roblox.createPlaceCache(Lute.fixture.host)
	local mounted = Roblox.buildPlaceTree(
		engine,
		ROOT .. "/place.project.json",
		{ cache = cache, host = Lute.fixture.host, files = Lute.fixture.files }
	)
	local layout = assert(bridge.layout)
	local runtime = Roblox.createPlaceRuntime(engine, mounted, {
		aliases = {},
		cache = cache,
		host = Lute.fixture.host,
		client = { name = "Runner", userId = 4, viewport = { x = 800, y = 600 } },
		beforeRender = layout.step,
	})
	booted = runtime
	own(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	table.insert(roots, assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui"))
	local scheduler = bridge.environment.scheduler
	local environment = table.clone(runtime.globals)
	environment.version = function(): string
		return "9.9.9.9"
	end
	local calls: { string } = {}
	local function run(code: string): Reply
		local finished, ok, value: unknown = false, false, nil
		scheduler.spawnTagged({ context = "client", source = "native-facts" }, function()
			ok, value = pcall(function(): unknown
				local answer = Lute.chunk.load(code, { environment = environment })()
				return answer
			end)
			finished = true
		end)
		for _ = 1, 4000 do
			if finished then
				break
			end
			runtime.step(0.05)
		end
		if not finished then
			return { ok = false, detail = "the command did not finish" }
		end
		return if ok then { ok = true, text = tostring(value) } else { ok = false, detail = tostring(value) }
	end
	local session: Facts.Session = {
		play = function(start: boolean): Reply
			table.insert(calls, "play " .. tostring(start))
			return { ok = true }
		end,
		ready = function(datamodel: string): Reply
			table.insert(calls, "ready " .. datamodel)
			return { ok = true }
		end,
		execute = function(datamodel: string, code: string): Reply
			table.insert(calls, "execute " .. datamodel)
			return run(code)
		end,
		report = function(datamodel: string, code: string, runId: string): Facts.Reported
			table.insert(calls, "report " .. runId)
			local body = string.find(code, "local http = ", 1, true)
			assert(body ~= nil, "the report code declares its services")
			local reply = run(string.sub(code, body))
			if reply.text == nil then
				return { problem = reply.detail }
			end
			return { report = StudioReply.report(reply.text, runId) }
		end,
	}
	return { session = session, calls = calls }
end

local function read(path: string): json.Object
	return assert(json.asObject(json.deserialize(fs.readFileToString(ROOT .. "/out/" .. path))))
end

local function options(lines: { string }): Facts.Options
	return {
		directory = ROOT .. "/out",
		log = function(line: string)
			table.insert(lines, line)
		end,
		faces = { Faces.named "BuilderSans-Regular-Normal", MONO },
		tokens = function(): { string }
			return TOKENS
		end,
		texts = { "AVAV l." },
		labels = LABELS,
		devices = { "hd_1080", "iphone_14", "xbox" },
	}
end

describe("native fact capture", function()
	it("captures faces, labels and devices through one session and resumes from what is on disk", function(own)
		local rehearsal = rehearse(own)
		local lines: { string } = {}
		expect(Facts.capture(rehearsal.session, options(lines))):toEqual {}
		expect(rehearsal.calls[1]):toBe "play true"
		expect(rehearsal.calls[2]):toBe "ready Client"
		expect(table.find(rehearsal.calls, "play false") ~= nil):toBe(true)

		local mono = assert(json.asObject(read("faces/RobotoMono-Regular-Normal.json").facts))
		expect(read("faces/RobotoMono-Regular-Normal.json").engineVersion):toBe "9.9.9.9"
		expect(#assert(json.asArray(mono.tokens))):toBe(#TOKENS)
		expect(#assert(json.asArray(mono.pairs))):toBe(0)
		local labels = assert(json.asArray(read("labels.json").facts))
		expect(#labels):toBe(#LABELS)
		local wrapped = assert(json.asArray(labels[1]))
		expect({ wrapped[2], wrapped[4], wrapped[5] }):toEqual { 32, 40, 40 }
		expect(
			table.find(
				lines,
				"device iphone_14 in Client (no info): LandscapeLeft 749x389, LandscapeRight 749x389, Portrait 389x762"
			) ~= nil
		):toBe(true)
		expect(table.find(lines, "device after stop in Edit: default") ~= nil):toBe(true)

		local again: { string } = {}
		table.clear(rehearsal.calls)
		expect(Facts.capture(rehearsal.session, options(again))):toEqual {}
		expect(rehearsal.calls):toEqual { "play true", "ready Client" }
		expect(again[#again]):toBe "devices: kept from an earlier run"
	end)

	it("turns device readings back into the recorded device facts", function(own)
		local rehearsal = rehearse(own)
		local result = Facts.outcome(function() end)
		local ids: { string } = {}
		for id in DeviceFacts.profiles do
			table.insert(ids, id)
		end
		local capture = assert(Facts.captureDevices(rehearsal.session, ids, function() end, result))
		expect(result.failures):toEqual {}
		local client = assert(json.asObject(capture.client))
		local profiles: { [string]: DeviceFacts.Profile } = {}
		for _, id in ids do
			profiles[id] = Record.profile(id, assert(json.asObject(client[id])))
			expect(profiles[id]):toEqual(DeviceFacts.profiles[id])
		end
		local source = Record.source(profiles, "9.9.9.9", fs.readFileToString "src/roblox/device-facts.luau")
		local written = Lute.chunk.load(source)()
		assert(type(written) == "table")
		expect(written.engineVersion):toBe "9.9.9.9"
		expect(written.profiles):toEqual(DeviceFacts.profiles)
	end)

	it("compares a recorded face inside the engine and names the first measurements that differ", function(own)
		local first = rehearse(own)
		local lines: { string } = {}
		local settings = options(lines)
		settings.faces, settings.devices = { MONO }, {}
		expect(Facts.capture(first.session, settings)):toEqual {}
		local capture = TextRecord.decode(read(`faces/{MONO.name}.json`).facts, MONO.name)
		local face = TextRecord.face(capture, MONO, "9.9.9.9")
		local same = assert(Facts.compareFace(rehearse(own, face).session, settings, MONO))
		expect(assert(json.asObject(same.facts)).differing):toBe(0)
		capture.advances[2][14] += 64
		local wider = TextRecord.face(capture, MONO, "9.9.9.9")
		local changed = assert(Facts.compareFace(rehearse(own, wider).session, settings, MONO))
		expect(tostring(assert(json.asObject(changed.facts)).description)):toContain '"A" at size 14, limit 0: recorded '
	end)

	it("reports every failed part and keeps the parts that succeeded", function(own)
		local rehearsal = rehearse(own)
		local lines: { string } = {}
		local broken = options(lines)
		broken.devices = { "hd_1080", "no_such_device" }
		broken.texts = { "unmeasured 🦄" }
		broken.faces = { MONO }
		local failures = Facts.capture(rehearsal.session, broken)
		expect(#failures):toBe(3)
		expect(failures[1]):toContain "text RobotoMono-Regular-Normal: "
		expect(failures[2]):toContain "device no_such_device in Client: "
		expect(failures[3]):toContain "device no_such_device in Edit: "
		expect(fs.exists(ROOT .. "/out/labels.json")):toBe(true)
		expect(fs.exists(ROOT .. "/out/devices.json")):toBe(false)
		expect(fs.exists(ROOT .. "/out/faces/RobotoMono-Regular-Normal.json")):toBe(false)
	end)

	it("stops at once when Studio does not start Play", function()
		local calls = 0
		local refused: Facts.Session = {
			play = function(): Reply
				return { ok = false, detail = "Play did not start" }
			end,
			ready = function(): Reply
				calls += 1
				return { ok = true }
			end,
			execute = function(): Reply
				calls += 1
				return { ok = true }
			end,
			report = function(): Facts.Reported
				calls += 1
				return {}
			end,
		}
		expect(Facts.capture(refused, options {})):toEqual { "play: Play did not start" }
		expect(calls):toBe(0)
	end)

	it("keeps a resolution rule only where every requested size agrees with it", function()
		local function reading(requests: string): json.Object
			return assert(json.asObject(json.deserialize([[{
				"orientation": "LandscapeLeft",
				"shapes": { "fixed": {
					"viewport": [1920, 1080], "guiInset": [0, 58, 0, 0], "topbar": [164, 0, 1920, 58],
					"areas": { "None": [0, -58, 1920, 1022] }, "displaySize": "Medium", "preferredInput": "Touch",
					"touch": true, "keyboard": false, "mouse": false, "gamepad": false, "tenFoot": false
				} },
				"requests": { "fixed": ]] .. requests .. "}}")))
		end
		local agreed = Record.profile("one", reading "[[800, 600, 799, 600], [1280, 720, 1279, 720]]")
		expect(agreed.shapes.fixed.trim):toEqual { 1, 0 }
		expect(agreed.orientation):toBe(nil)
		expect(Record.profile("two", reading "[[800, 600, 799, 600], [1280, 720, 1280, 720]]").shapes.fixed.trim):toBe(
			nil
		)
		local missing = reading "[]"
		missing.shapes = json.object { fixed = json.object {} }
		expect(function()
			Record.profile("three", missing)
		end):toThrow "three fixed viewport is missing from the device capture"
	end)
end)

return nil
