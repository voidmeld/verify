--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local temporary = require "./temporary"
local Lute = require "../src/lute"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Wire = require "../src/lute/wire"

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
