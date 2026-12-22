--!strict

local fs = require "@std/fs"
local Lute = require "../src/lute"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Wire = require "../src/lute/wire"

local PNG = "iVBORw0KGgp2ZXJpZnktZnJhbWU="

export type Event = { label: string, at: number, arguments: { [string]: unknown } }

export type Fake = {
	transport: Lute.StudioTransport,
	events: { Event },
	clock: { now: number },
	states: { string },
	startReply: Lute.StudioExchange?,
	stopText: ((recording: number) -> string)?,
	source: string,
	replies: { [string]: string },
	errors: { [string]: string },
	exchanges: { [string]: Lute.StudioExchange },
	respond: ((code: string, datamodel: string) -> Lute.StudioExchange?)?,
}

local function text(value: string): unknown
	return { content = { { type = "text", text = value } } }
end

local function failure(value: string): unknown
	return { isError = true, content = { { type = "text", text = value } } }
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
		errors = {},
		exchanges = {},
		respond = nil,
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
			local exchange = self.exchanges[label]
			if exchange ~= nil then
				return exchange
			end
			if tool == "list_roblox_studios" then
				return { status = "answered", result = text '[{"id":"studio-a","name":"Gallery"}]' }
			elseif tool == "execute_luau" then
				if arguments.code == "return tostring(game.PlaceId)" then
					return { status = "answered", result = text "12" }
				end
				if arguments.code == "page" then
					return { status = "answered", result = text '{"score":1}' }
				end
				local respond = self.respond
				local custom = if respond ~= nil
					then respond(tostring(arguments.code), tostring(arguments.datamodel_type))
					else nil
				if custom ~= nil then
					return custom
				end
				local raised = self.errors[tostring(arguments.code)]
				if raised ~= nil then
					return { status = "answered", result = failure(raised) }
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

local LOST: Lute.StudioExchange = { status = "unanswered", detail = "studio_mcp_exited", lost = true }
local IDLE = "{}"
local DONE = '{"done":true}'

local function held(name: string): string
	return ('{"checkpoint":"%s","held":true}'):format(name)
end

local function passed(name: string): string
	return ('{"checkpoint":"%s","held":false}'):format(name)
end

return {
	LOST = LOST,
	IDLE = IDLE,
	DONE = DONE,
	held = held,
	passed = passed,
	text = text,
	failure = failure,
	fake = fake,
	session = session,
	options = options,
	labels = labels,
	at = at,
}
