--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local temporary = require "./temporary"
local Lute = require "../src/lute"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Wire = require "../src/lute/wire"
local Scenario = require "../src/lute/studio-scenario"

local PNG = "iVBORw0KGgp2ZXJpZnktZnJhbWU="

type Event = { label: string, at: number, arguments: { [string]: unknown } }

type Fake = {
	transport: Lute.StudioTransport,
	events: { Event },
	clock: { now: number },
	states: { string },
	startReply: Lute.StudioExchange?,
	stopText: ((recording: number) -> string)?,
	source: string,
	replies: { [string]: string },
}

local function text(value: string): unknown
	return { content = { { type = "text", text = value } } }
end

local function fake(directory: string, states: { string }): Fake
	local index = 0
	local recordings = 0
	local self: Fake = {
		events = {},
		clock = { now = 100 },
		states = states,
		startReply = nil,
		stopText = nil,
		source = directory .. "/studio-recording.mp4",
		replies = {},
		transport = {
			call = function(): Lute.StudioExchange
				return { status = "unsent", detail = "unset" }
			end,
			close = function() end,
		},
	}
	self.transport = {
		call = function(tool: string, argumentsJson: string): Lute.StudioExchange
			local arguments = Wire.record(Wire.parse(argumentsJson))
			local label = tool
			if tool == "execute_luau" then
				label = tostring(arguments.code)
			elseif tool == "video_capture" then
				label = if arguments.is_start == true then "record" else "stop recording"
			elseif tool == "start_stop_play" then
				label = if arguments.is_start == true then "play" else "stop play"
			end
			table.insert(self.events, { label = label, at = self.clock.now, arguments = arguments })
			if tool == "list_roblox_studios" then
				return { status = "answered", result = text '[{"id":"studio-a","name":"Gallery"}]' }
			elseif tool == "execute_luau" then
				if arguments.code == "return tostring(game.PlaceId)" then
					return { status = "answered", result = text "12" }
				end
				if arguments.code == "page" then
					return { status = "answered", result = text '{"score":1}' }
				end
				local scripted = self.replies[tostring(arguments.code)]
				if scripted ~= nil then
					return { status = "answered", result = text(scripted) }
				end
				if arguments.code == "poll" then
					index = math.min(index + 1, #self.states)
					return { status = "answered", result = text(self.states[index]) }
				end
				return { status = "answered", result = text "ok" }
			elseif tool == "screen_capture" then
				return {
					status = "answered",
					result = { content = { { type = "image", mimeType = "image/png", data = PNG } } },
				}
			elseif tool == "video_capture" then
				if arguments.is_start == true then
					return self.startReply or { status = "answered", result = text "recording" }
				end
				recordings += 1
				fs.writeStringToFile(self.source, "mp4-bytes-" .. recordings)
				local stopText = self.stopText
				local reply = if stopText ~= nil
					then stopText(recordings)
					else Wire.encode {
						recording_id = "rec-" .. recordings,
						status = "completed",
						artifacts = { video = self.source, manifest = directory .. "/manifest.json" },
						warnings = {},
					}
				return { status = "answered", result = text(reply) }
			end
			return { status = "answered", result = text "ok" }
		end,
		close = function() end,
	}
	return self
end

local function session(self: Fake): Lute.StudioSession
	local opened, refusal = Lute.studio.attach {
		authorize = function(): Lute.StudioAuthorization
			return { ok = true }
		end,
		studioId = "studio-a",
		transport = self.transport,
	}
	assert(opened ~= nil, refusal and refusal.detail or "attach failed")
	return opened
end

local function options(self: Fake, directory: string, clips: { Checkpoints.Clip }?): Checkpoints.Options
	return {
		directory = directory .. "/frames",
		poll = "poll",
		release = function(name: string): string
			return "release:" .. name
		end,
		pollSeconds = 0.5,
		deadlineSeconds = 60,
		clips = clips,
		now = function(): number
			return self.clock.now
		end,
		wait = function(seconds: number)
			self.clock.now += seconds
		end,
	}
end

local function labels(self: Fake): { string }
	local names: { string } = {}
	for _, event in self.events do
		if event.label ~= "list_roblox_studios" then
			table.insert(names, event.label)
		end
	end
	return names
end

local function at(self: Fake, label: string): number?
	for _, event in self.events do
		if event.label == label then
			return event.at
		end
	end
	return nil
end

local IDLE = "{}"
local DONE = '{"done":true}'

local function held(name: string): string
	return ('{"checkpoint":"%s","held":true}'):format(name)
end

local function settings(self: Fake, root: string): Scenario.RecordOptions
	return {
		attach = {
			studioId = "studio-a",
			transport = self.transport,
			authorize = function()
				return { ok = true }
			end,
		},
		place = { placeId = "12", localFile = "gallery.rbxl" },
		root = root,
		runId = "sample-1",
		scenarioId = "visit",
		prepare = function(_, directory)
			local drive = options(self, directory, { { from = "entry" } })
			drive.expected = { "entry" }
			drive.reset = "reset"
			drive.result = function()
				return "page"
			end
			return drive, { commit = "abc", tree = "def", clean = true, digest = "build-id" }
		end,
		judge = function(outcome)
			return { ok = outcome.result == '{"score":1}', fields = { score = 1 } }
		end,
	}
end

describe("recorded Studio scenarios", function()
	it("checks the borrowed lock and seals the frame, recording and result under one identity", function(_, context)
		local root = temporary(context, "verify-record")
		local self = fake(root, { held "entry", DONE })
		local config = settings(self, root)
		config.lock = { path = root .. "/lock", owner = "worker" }
		fs.writeStringToFile(root .. "/lock", "other")
		expect(pcall(Scenario.record, config)):toBe(false)
		expect(#self.events):toBe(0)
		fs.writeStringToFile(root .. "/lock", "worker\n")
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(true)
		expect(fs.readFileToString(root .. "/lock")):toBe "worker\n"
		local run = Wire.record(Wire.parse(fs.readFileToString(receipt.path)))
		expect(run.score):toBe(1)
		expect(run.reset):toBe(true)
		expect(run.stopped):toBe(true)
		expect(fs.readFileToString(root .. "/sample-1/result.json")):toBe '{"score":1}'
		local report = Wire.decode(fs.readFileToString(root .. "/sample-1/evidence.json"))
		local result = report.results[1]
		expect(result.id):toBe "visit"
		expect(result.artifacts[1].name):toBe "result.json"
		local artifacts = assert(result.evidence).checkpoints[1].artifacts
		expect(#artifacts):toBe(2)
		expect(artifacts[2].mediaType):toBe "video/mp4"
		for _, artifact in artifacts do
			local identity = assert(artifact.provenance)
			expect(identity.runId):toBe "sample-1"
			expect(identity.build.tree):toBe "def"
			expect(identity.checkpoint):toBe "entry"
			expect(artifact.sha256):toBe(Lute.evidenceStore.sha256(fs.readFileToString(artifact.reference)))
		end
		expect(pcall(Scenario.record, config)):toBe(false)
	end)

	it("refuses missing frames even when the host accepts the result", function(_, context)
		local root = temporary(context, "verify-missing")
		local receipt = Scenario.record(settings(fake(root, { DONE }), root))
		expect(receipt.ok):toBe(false)
		local run = Wire.record(Wire.parse(fs.readFileToString(receipt.path)))
		expect(run.missingImages):toEqual { "entry" }
		expect(run.unobserved):toEqual { "entry" }
	end)

	it("keeps sealing issues in a failed receipt", function(_, context)
		local root = temporary(context, "verify-unreadable")
		local config = settings(fake(root, { held "entry", DONE }), root)
		config.judge = function(outcome: Checkpoints.Outcome, _: string): Scenario.Judgment
			fs.remove(assert(outcome.clips[1].path))
			return { ok = true }
		end
		local receipt = Scenario.record(config)
		expect(receipt.ok):toBe(false)
		local run = Wire.record(Wire.parse(fs.readFileToString(receipt.path)))
		expect(#Wire.array(run.sealIssues)):toBe(1)
		expect(Wire.decode(fs.readFileToString(root .. "/sample-1/evidence.json")).failed):toBe(1)
	end)
end)

describe("scenario viewport sweeps", function()
	local Viewport = Scenario.viewport
	local function sweepOptions(self: Fake, root: string, viewports: { Scenario.Viewport }): Scenario.SweepOptions
		local base = settings(self, root)
		for _, view in viewports do
			self.replies[Viewport.scaling(view)] = "viewport-scaling:FitToWindow"
			self.replies[Viewport.reset(view, "FitToWindow")] = "viewport-reset"
		end
		return {
			attach = base.attach,
			place = base.place,
			root = root,
			scenarioId = "visit",
			viewports = viewports,
			runId = function(view: Scenario.Viewport): string
				return "visit-" .. view.name
			end,
			prepare = function(session, directory, _view)
				return base.prepare(session, directory)
			end,
			judge = function(outcome, directory, view)
				local judgment = base.judge(outcome, directory)
				judgment.fields = { width = view.width }
				return judgment
			end,
		}
	end

	it("records one sealed run per named viewport and merges the receipts", function(_, context)
		local root = temporary(context, "verify-sweep")
		local self = fake(root, { held "entry", DONE, held "entry", DONE })
		local desktop, phone = Viewport.profile "desktop", Viewport.profile "phone_portrait"
		self.replies[Viewport.source(desktop)] = Viewport.marker(desktop)
		self.replies[Viewport.source(phone)] = Viewport.marker(phone)
		local swept = Scenario.sweep(sweepOptions(self, root, { desktop, phone }))
		expect(swept.ok):toBe(true)
		expect(swept.failed):toEqual {}
		expect(#swept.entries):toBe(2)
		for index, name in { "desktop", "phone_portrait" } do
			local entry = swept.entries[index]
			expect({ entry.viewport, entry.runId, entry.ok }):toEqual { name, "visit-" .. name, true }
			local run = Wire.record(Wire.parse(fs.readFileToString(assert(entry.receipt).path)))
			expect(run.viewport):toBe(name)
			expect(run.width):toBe(Viewport.profile(name).width)
			local report = Wire.decode(fs.readFileToString(root .. "/visit-" .. name .. "/evidence.json"))
			local artifact = assert(report.results[1].evidence).checkpoints[1].artifacts[1]
			expect(assert(artifact.provenance).device):toBe(name)
		end
		local kinds = labels(self)
		expect(table.find(kinds, Viewport.source(desktop)) ~= nil):toBe(true)
		expect(table.find(kinds, Viewport.reset(phone, "FitToWindow")) ~= nil):toBe(true)
	end)

	it("leaves a drive table that prepare reuses for every viewport untouched", function(_, context)
		local root = temporary(context, "verify-sweep-shared")
		local self = fake(root, { held "entry", DONE, held "entry", DONE })
		local desktop, console = Viewport.profile "desktop", Viewport.profile "console"
		self.replies[Viewport.source(desktop)] = Viewport.marker(desktop)
		self.replies[Viewport.source(console)] = Viewport.marker(console)
		local options = sweepOptions(self, root, { desktop, console })
		local base = settings(self, root)
		local shared: Checkpoints.Options? = nil
		options.prepare = function(session, directory, _view)
			local drive, build = base.prepare(session, directory)
			local reused = shared or drive
			shared = reused
			reused.directory = drive.directory
			return reused, build
		end
		local swept = Scenario.sweep(options)
		expect(swept.ok):toBe(true)
		expect(assert(shared).viewport):toBe(nil)
		local run = Wire.record(Wire.parse(fs.readFileToString(assert(swept.entries[2].receipt).path)))
		expect(run.viewport):toBe "console"
	end)

	it("keeps a failed viewport in the merged result and can stop the remaining ones", function(_, context)
		local root = temporary(context, "verify-sweep-failed")
		local desktop, phone, console =
			Viewport.profile "desktop", Viewport.profile "phone_portrait", Viewport.profile "console"
		local self = fake(root, { held "entry", DONE })
		self.replies[Viewport.source(desktop)] = "viewport|desktop|800x600"
		self.replies[Viewport.source(phone)] = Viewport.marker(phone)
		self.replies[Viewport.source(console)] = Viewport.marker(console)
		local swept = Scenario.sweep(sweepOptions(self, root, { desktop, phone }))
		expect(swept.ok):toBe(false)
		expect(swept.failed):toEqual { "desktop" }
		expect(swept.entries[1].detail):toContain "viewport readback mismatch"
		expect(swept.entries[2].ok):toBe(true)

		local stopping = sweepOptions(fake(root, { DONE }), root, { console, phone })
		stopping.stopAfterFailure = true
		stopping.runId = function(view: Scenario.Viewport): string
			return "stopped-" .. view.name
		end
		local stopped = Scenario.sweep(stopping)
		expect(stopped.failed):toEqual { "console" }
		expect(stopped.skipped):toEqual { "phone_portrait" }
		expect(#stopped.entries):toBe(1)
	end)

	it("refuses an empty sweep and repeated viewport names or run ids before it attaches", function(_, context)
		local root = temporary(context, "verify-sweep-invalid")
		local self = fake(root, { DONE })
		local desktop = Viewport.profile "desktop"
		expect((pcall(Scenario.sweep, sweepOptions(self, root, {})))):toBe(false)
		expect((pcall(Scenario.sweep, sweepOptions(self, root, { desktop, desktop })))):toBe(false)
		local sameIds = sweepOptions(self, root, { desktop, Viewport.profile "console" })
		sameIds.runId = function(): string
			return "same"
		end
		expect((pcall(Scenario.sweep, sameIds))):toBe(false)
		expect(#self.events):toBe(0)
	end)
end)

describe("checkpoint clips", function()
	it("records a lead before the release and a tail after it, then copies the clip", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self =
			fake(root, { IDLE, held "strike", IDLE, IDLE, IDLE, IDLE, IDLE, IDLE, IDLE, IDLE, IDLE, IDLE, DONE })
		local outcome = Checkpoints.drive(
			session(self),
			options(self, root, { { from = "strike", leadSeconds = 1.5, tailSeconds = 2 } })
		)
		expect(outcome.status):toBe "done"
		expect(outcome.warnings):toEqual {}
		expect(labels(self)):toEqual {
			"play",
			"poll",
			"poll",
			"screen_capture",
			"record",
			"release:strike",
			"poll",
			"poll",
			"poll",
			"poll",
			"stop recording",
			"poll",
			"poll",
			"poll",
			"poll",
			"poll",
			"poll",
			"poll",
			"get_console_output",
			"stop play",
		}
		expect(at(self, "record")):toBe(100.5)
		expect(at(self, "release:strike")):toBe(102)
		expect(at(self, "stop recording")):toBe(104)
		local video = self.events[6].arguments
		expect(video.studio_id):toBe "studio-a"
		expect(video.datamodel_type):toBe "Client"
		expect(video.is_start):toBe(true)
		expect(#outcome.clips):toBe(1)
		local clip = outcome.clips[1]
		expect(clip.name):toBe "strike"
		expect(clip.from):toBe "strike"
		expect(clip.to):toBe "strike"
		expect(clip.status):toBe "completed"
		expect(clip.recordingId):toBe "rec-1"
		expect(clip.path):toBe(root .. "/frames/clips/strike.mp4")
		expect(clip.startedAt):toBe(100.5)
		expect(clip.stoppedAt):toBe(104)
		expect(clip.seconds):toBe(3.5)
		expect(clip.leadSeconds):toBe(1.5)
		expect(clip.tailSeconds):toBe(2)
		expect(fs.readFileToString(root .. "/frames/clips/strike.mp4")):toBe "mp4-bytes-1"
		local image = outcome.checkpoints[1].image
		expect(if image ~= nil then image.reference else nil):toBe(root .. "/frames/01-strike.png")
	end)

	it("records from a start checkpoint to the tail after an end checkpoint", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self = fake(root, { held "windup", IDLE, held "contact", IDLE, IDLE, DONE })
		self.stopText = function(recording: number): string
			return Wire.encode {
				recording_id = "rec-" .. recording,
				status = "partial",
				artifacts = { video = self.source },
				capture_warnings = { "duration limit reached" },
			}
		end
		local outcome = Checkpoints.drive(
			session(self),
			options(self, root, { { from = "windup", to = "contact", leadSeconds = 0, tailSeconds = 0.75 } })
		)
		expect(outcome.status):toBe "done"
		expect(labels(self)):toEqual {
			"play",
			"poll",
			"screen_capture",
			"record",
			"release:windup",
			"poll",
			"poll",
			"screen_capture",
			"release:contact",
			"poll",
			"poll",
			"stop recording",
			"poll",
			"get_console_output",
			"stop play",
		}
		local clip = outcome.clips[1]
		expect(clip.name):toBe "windup-contact"
		expect(clip.status):toBe "partial"
		expect(clip.seconds):toBe(1.25)
		expect(clip.warnings):toEqual { "duration limit reached" }
		expect(clip.path):toBe(root .. "/frames/clips/windup-contact.mp4")
		expect(outcome.warnings):toEqual {
			"clip windup-contact: duration limit reached",
			"clip windup-contact: the capture ended early with status partial",
		}
	end)

	it("reports a failed start as a warning and keeps driving the scenario", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self = fake(root, { held "strike", held "landing", DONE })
		self.startReply = { status = "answered", detail = "video capture is unavailable" }
		local outcome = Checkpoints.drive(session(self), options(self, root, { { from = "strike" } }))
		expect(outcome.status):toBe "done"
		expect(#outcome.checkpoints):toBe(2)
		expect(outcome.clips[1].status):toBe "failed"
		expect(outcome.clips[1].path):toBeNil()
		expect(outcome.warnings):toEqual {
			"clip strike: start recording: video capture is unavailable (answered)",
		}
		expect(at(self, "stop recording")):toBeNil()
	end)

	it("reports a stop without a clip file as a failed capture", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self = fake(root, { held "strike", DONE })
		self.stopText = function(): string
			return '{"recording_id":"rec-9","status":"completed","artifacts":{}}'
		end
		local outcome = Checkpoints.drive(
			session(self),
			options(self, root, { { from = "strike", leadSeconds = 0, tailSeconds = 0 } })
		)
		expect(outcome.status):toBe "done"
		expect(outcome.clips[1].status):toBe "failed"
		expect(outcome.clips[1].seconds):toBe(0)
		expect(outcome.warnings[1]):toContain "video capture returned no .mp4 path"
	end)

	it("stops an unfinished clip before Play stops and reports clips that never started", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self = fake(root, { held "windup", IDLE, DONE })
		local outcome = Checkpoints.drive(
			session(self),
			options(self, root, {
				{ from = "windup", to = "contact", leadSeconds = 0 },
				{ from = "landing", name = "fall" },
			})
		)
		expect(outcome.status):toBe "done"
		expect(labels(self)):toEqual {
			"play",
			"poll",
			"screen_capture",
			"record",
			"release:windup",
			"poll",
			"poll",
			"stop recording",
			"get_console_output",
			"stop play",
		}
		expect(outcome.clips[1].status):toBe "partial"
		expect(outcome.clips[1].path):toBe(root .. "/frames/clips/windup-contact.mp4")
		expect(outcome.clips[2].status):toBe "skipped"
		expect(outcome.warnings):toEqual {
			"clip windup-contact: end checkpoint contact did not pause",
			"clip fall: start checkpoint landing did not pause",
		}
	end)

	it("records nothing unless clips are requested", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self = fake(root, { held "strike", DONE })
		local outcome = Checkpoints.drive(session(self), options(self, root, nil))
		expect(outcome.status):toBe "done"
		expect(outcome.clips):toEqual {}
		expect(outcome.warnings):toEqual {}
		expect(at(self, "record")):toBeNil()
	end)

	it("refuses invalid clip requests before Play starts", function(_, caseContext)
		local root = temporary(caseContext, "verify-clips")
		local self = fake(root, { DONE })
		local outcome = Checkpoints.drive(
			session(self),
			options(self, root, { { from = "strike" }, { from = "strike", name = "again" } })
		)
		expect(outcome.status):toBe "faulted"
		expect(outcome.detail):toBe "two clips start at checkpoint strike"
		expect(at(self, "play")):toBeNil()
		local negative =
			Checkpoints.drive(session(self), options(self, root, { { from = "strike", tailSeconds = -1 } }))
		expect(negative.detail):toBe "clip 1 needs finite, non-negative leadSeconds and tailSeconds"
	end)

	it("warns when the session cannot record video", function()
		local calls: { string } = {}
		local function answered(value: string?): Lute.StudioResponse
			return { ok = true, delivery = "answered", refused = false, expired = false, text = value }
		end
		local states = { held "strike", DONE }
		local index = 0
		local driven: Checkpoints.Session = {
			execute = function(_: string, code: string): Lute.StudioResponse
				table.insert(calls, code)
				if code == "poll" then
					index += 1
					return answered(states[index])
				end
				return answered "ok"
			end,
			play = function(): Lute.StudioResponse
				return answered "ok"
			end,
			capture = function(): Lute.StudioResponse
				return answered "captured"
			end,
			console = function(): Lute.StudioResponse
				return answered ""
			end,
		}
		local outcome = Checkpoints.drive(driven, {
			directory = "frames",
			poll = "poll",
			release = function(name: string): string
				return "release:" .. name
			end,
			pollSeconds = 0,
			clips = { { from = "strike" } },
		})
		expect(outcome.status):toBe "done"
		expect(outcome.clips[1].status):toBe "failed"
		expect(outcome.warnings):toEqual { "clip strike: the session cannot record video" }
		expect(calls):toEqual { "poll", "release:strike", "poll" }
	end)
end)

return nil
