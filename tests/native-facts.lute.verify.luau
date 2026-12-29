--!strict

local Test = require "./harness"
local PF = require "./lib/place-fixture"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local Client = require "./client-probe"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local json = require "@std/json"
local Lute = require "../src/lute"
local StudioReply = require "../src/lute/studio-reply"
local Roblox = require "../src/roblox"
local DeviceFacts = require "../src/roblox/device-facts"
local Check = require "../tools/lib/native-check"
local Facts = require "../tools/lib/native-facts"
local Record = require "../tools/lib/device-record"
local TextRecord = require "../tools/lib/text-record"
local Faces = require "../tools/lib/text-faces"
local Values = require "../src/roblox/ui-values"
local Labels = require "./fixtures/text-label-cases"

type Reply = { ok: boolean, text: string?, detail: string? }

local ROOT = ".lute/tmp/verify-native-facts"
local Viewport = Lute.scenario.viewport
local MONO = Faces.named "RobotoMono-Regular-Normal"
local CHARACTERS = { " ", "A", "H", "V", "l", ".", "…", "▣", "◉" }
local GEOMETRY =
	{ "viewport", "guiInset", "topbar", "areas", "screens", "displaySize", "preferredInput", "scalingMode" }
local LABELS: { Labels.Case } = {
	{ family = "BuilderSans", size = 16, text = "AAAA AVAV", width = 40, height = 40, wrapped = true },
	{ family = "BuilderSans", size = 16, text = "AAAA AVAV", width = 40, height = 20, truncate = "AtEnd" },
	{ family = "BuilderSans", size = 14, text = "Wrapped text", width = 60, height = 50, service = true },
}

type Rehearsal = { session: Facts.Session, calls: { string } }

local function rehearse(own: (() -> ...unknown) -> (), recorded: json.Object?, prelude: string?): Rehearsal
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
								["text-metrics-shaper"] = { ["$path"] = "../../../src/roblox/text-metrics-shaper.luau" },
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
			roots = constant(roots),
			viewport = constant { X = 800, Y = 600 },
		},
	})
	own(bridge.close)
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
	PF.ownRuntime(own, runtime)
	Client.mount(roots, runtime)
	local scheduler = bridge.environment.scheduler
	local environment = table.clone(runtime.globals)
	environment.version = constant "9.9.9.9"
	local calls: { string } = {}
	local function run(code: string): Reply
		local finished, ok, value: unknown = false, false, nil
		scheduler.spawnTagged({ context = "client", source = "native-facts" }, function()
			ok, value = pcall(function(): unknown
				local answer = Lute.chunk.load((prelude or "") .. code, { environment = environment })()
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

local function loading(finished: string): string
	return ([==[
local real, readings, finished = game, 0, %s
local service = {GetTextBoundsAsync = function(_, parameters)
 local bounds = real:GetService("TextService"):GetTextBoundsAsync(parameters)
 if parameters.Text == "AVAV l." and parameters.Size == 50 and parameters.Width == 0 then readings += 1 end
 local _, borrowed = string.gsub(parameters.Text, "◉", "")
 return {X = bounds.X + borrowed * (if finished then math.max(0, finished - readings) else readings), Y = bounds.Y}
end}
local game = setmetatable({GetService = function(_, name)
 return if name == "TextService" then service else real:GetService(name)
end}, {__index = function(_, key) return real[key] end})
]==]):format(finished)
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
		characters = CHARACTERS,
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
		expect(#assert(json.asArray(mono.tokens))):toBe(#CHARACTERS)
		expect(#assert(json.asArray(mono.pairs))):toBe(0)
		local labels = assert(json.asArray(read("labels.json").facts))
		expect(#labels):toBe(#LABELS)
		expect({ read("labels.json").displayScale, read("devices.json").displayScale }):toEqual { 1, 1 }
		local wrapped = assert(json.asArray(labels[1]))
		expect({ wrapped[2], wrapped[4], wrapped[5] }):toEqual { 32, 40, 40 }
		expect(
			table.find(
				lines,
				"device iphone_14 in Client (no info): LandscapeLeft 750x390, LandscapeRight 750x390, Portrait 390x763"
			) ~= nil
		):toBe(true)
		expect(table.find(lines, "device after stop in Edit: default") ~= nil):toBe(true)

		local again: { string } = {}
		table.clear(rehearsal.calls)
		expect(Facts.capture(rehearsal.session, options(again))):toEqual {}
		expect(rehearsal.calls):toEqual { "play true", "ready Client", "report native-scale" }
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
		local recorded =
			assert(json.asObject(json.deserialize(fs.readFileToString "tests/fixtures/device-readings.json")))
		local devices, compared = assert(json.asObject(recorded.client)), 0
		for _, id in ids do
			local wanted = assert(json.asObject(assert(json.asObject(devices[id])).shapes))
			local simulated = assert(json.asObject(assert(json.asObject(client[id])).shapes))
			for _, orientation in Record.names(wanted) do
				local native, shown =
					assert(json.asObject(wanted[orientation])), assert(json.asObject(simulated[orientation]))
				for _, key in GEOMETRY do
					expect(native[key] ~= nil):toBe(true)
					expect(Check.compared(`{id} {orientation} {key}`, native[key], shown[key])):toEqual {}
					compared += 1
				end
			end
		end
		expect(compared >= #ids * #GEOMETRY):toBe(true)
		local source = Record.source(profiles, "9.9.9.9", fs.readFileToString "src/roblox/device-facts.luau")
		local written = Lute.chunk.load(source)()
		assert(type(written) == "table")
		expect(written.engineVersion):toBe "9.9.9.9"
		expect(written.profiles):toEqual(DeviceFacts.profiles)
	end)

	it("lays out every recorded label as Studio did", function(own)
		local recorded =
			assert(json.asObject(json.deserialize(fs.readFileToString "tests/fixtures/text-label-readings.json")))
		local simulated = assert(Facts.captureLabels(rehearse(own).session, Labels))
		expect(Check.compared("label", recorded.facts, simulated.facts)):toEqual {}
	end)

	it("restores the scaling mode that Studio had before the devices were read", function(own)
		local session = rehearse(own).session
		local first = Viewport.profile "desktop"
		local function mode(): string?
			return Viewport.scalingMode(session.execute("Client", Viewport.scaling(first)).text)
		end
		local before = mode()
		expect(before):toBe "ScaleToPhysicalSize"
		local result = Facts.outcome(function() end)
		Facts.captureDevices(session, { "hd_1080", "no_such_device" }, function() end, result)
		expect(#result.failures):toBe(2)
		expect(mode()):toBe(before)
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
		local wider = TextRecord.face(capture, MONO, "9.9.9.9")
		local row = assert(json.asObject(assert(json.asArray(wider.sizes))[14]))
		local advances = assert(json.asArray(row.advances))
		advances[2] = Values.number(advances[2]) + 64
		local changed = assert(Facts.compareFace(rehearse(own, wider).session, settings, MONO))
		expect(tostring(assert(json.asObject(changed.facts)).description)):toContain '"A" at size 14, limit 0: recorded '
	end)

	it(
		"measures a face again when a fallback font finished loading in between, and refuses one that never does",
		function(own)
			local settings = options {}
			settings.characters, settings.faces = { " ", "A", "V", "l", ".", "…", "▣", "◉" }, { MONO }
			local function captured(prelude: string?): (json.Object?, string?)
				local lines: { string } = {}
				local chosen = table.clone(settings)
				chosen.log = function(line: string)
					table.insert(lines, line)
				end
				chosen.labels, chosen.devices = {}, {}
				local failures = Facts.capture(rehearse(own, nil, prelude).session, chosen)
				if #failures > 0 then
					return nil, table.concat(failures, "\n")
				end
				return read(`faces/{MONO.name}.json`), nil
			end
			local settled = assert(captured())
			expect(captured(loading "1")):toEqual(settled)
			local refused, problem = captured(loading "nil")
			expect(refused):toBe(nil)
			expect(problem):toContain "a font was still loading while its characters were measured"

			local face = TextRecord.face(TextRecord.decode(settled.facts, MONO.name), MONO, "9.9.9.9")
			local compared = assert(Facts.compareFace(rehearse(own, face, loading "1").session, settings, MONO))
			expect(assert(json.asObject(compared.facts)).differing):toBe(0)
		end
	)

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
		local function reading(requests: string, topbar: string?): json.Object
			return assert(json.asObject(json.deserialize([[{
				"orientation": "LandscapeLeft",
				"shapes": { "fixed": {
					"viewport": [1920, 1080], "guiInset": [0, 58, 0, 0], "topbar": [164, 0, ]] .. (topbar or "1920") .. [[, 58],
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
		throws("three fixed viewport is missing from the device capture", Record.profile, "three", missing)
		expect(function()
			Record.profile("four", reading("[]", "1120"))
		end):toThrow "four fixed has a topbar that ends at 1120 in a viewport 1920 wide"
		local console = reading "[]"
		console.info = json.object { form = "Console" }
		throws("five is a console without a gamepad", Record.profile, "five", console)
	end)
end)

return nil
