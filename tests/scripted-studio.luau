--!strict

local fs = require "@std/fs"
local Lute = require "../src/lute"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Wire = require "../src/lute/wire"

local PNG = "iVBORw0KGgp2ZXJpZnktZnJhbWU="
local FIXED: { [string]: string } = { ["return tostring(game.PlaceId)"] = "12", page = '{"score":1}' }

export type Event = { label: string, at: number, arguments: { [string]: unknown } }

export type Fake = {
	transport: Lute.StudioTransport,
	events: { Event },
	clock: { now: number },
	states: { string },
	polls: number,
	recordings: number,
	directory: string,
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

local function answered(value: string): Lute.StudioExchange
	return { status = "answered", result = text(value) }
end

local function execute(self: Fake, code: string, datamodel: string): Lute.StudioExchange
	local fixed = FIXED[code]
	if fixed ~= nil then
		return answered(fixed)
	end
	local custom = if self.respond ~= nil then self.respond(code, datamodel) else nil
	if custom ~= nil then
		return custom
	end
	local raised = self.errors[code]
	if raised ~= nil then
		return { status = "answered", result = failure(raised) }
	end
	local scripted = self.replies[code]
	if scripted == nil and code == "poll" then
		self.polls = math.min(self.polls + 1, #self.states)
		return answered(self.states[self.polls])
	end
	return answered(scripted or "ok")
end

local function exchange(self: Fake, tool: string, argumentsJson: string): Lute.StudioExchange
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
	local known = self.exchanges[label]
	if known ~= nil then
		return known
	end
	if tool == "list_roblox_studios" then
		return answered '[{"id":"studio-a","name":"Gallery"}]'
	elseif tool == "execute_luau" then
		return execute(self, label, tostring(arguments.datamodel_type))
	elseif tool == "screen_capture" then
		return {
			status = "answered",
			result = { content = { { type = "image", mimeType = "image/png", data = PNG } } },
		}
	elseif label == "record" then
		return self.startReply or answered "recording"
	elseif tool == "video_capture" then
		self.recordings += 1
		fs.writeStringToFile(self.source, "mp4-bytes-" .. self.recordings)
		return answered(if self.stopText ~= nil
			then self.stopText(self.recordings)
			else Wire.encode {
				recording_id = "rec-" .. self.recordings,
				status = "completed",
				artifacts = { video = self.source, manifest = self.directory .. "/manifest.json" },
				warnings = {},
			})
	end
	return answered "ok"
end

local function fake(directory: string, states: { string }): Fake
	local transport: Lute.StudioTransport = {
		call = function(): Lute.StudioExchange
			return { status = "unsent", detail = "unset" }
		end,
		close = function() end,
	}
	local self: Fake = {
		transport = transport,
		directory = directory,
		events = {},
		clock = { now = 100 },
		states = states,
		polls = 0,
		recordings = 0,
		source = directory .. "/studio-recording.mp4",
		replies = {},
		errors = {},
		exchanges = {},
		startReply = nil,
		stopText = nil,
		respond = nil,
	}
	transport.call = function(tool: string, argumentsJson: string): Lute.StudioExchange
		return exchange(self, tool, argumentsJson)
	end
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
	answered = answered,
	failure = failure,
	fake = fake,
	session = session,
	options = options,
	labels = labels,
	at = at,
}
