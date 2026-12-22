--!strict

local task = require "@std/task"
local Attach = require "./studio-attach"
local Observers = require "./studio-observers"
local Readback = require "./scenario-readback"
local Shape = require "../core/shape"
local Reply = require "./studio-reply"
local Wire = require "./wire"
local Viewport = require "./studio-viewport"

export type Session = {
	execute: (datamodel: string, code: string) -> Attach.Response,
	play: (start: boolean) -> Attach.Response,
	capture: (options: Attach.CaptureOptions?) -> Attach.Response,
	console: () -> Attach.Response,
	read video: ((start: boolean, save: Attach.VideoSave?) -> Attach.Response)?,
}

export type Clip = {
	read from: string,
	read to: string?,
	read name: string?,
	read leadSeconds: number?,
	read tailSeconds: number?,
}

export type Observer = Observers.Observer
export type Observation = Observers.Observation

export type Options = {
	directory: string,
	poll: string,
	release: (checkpoint: string) -> string,
	arm: string?,
	result: ((offset: number, size: number) -> string)?,
	reset: string?,
	context: string?,
	expected: { read [number]: string }?,
	deadlineSeconds: number?,
	pollSeconds: number?,
	pageBytes: number?,
	clips: { read [number]: Clip }?,
	observers: { read [number]: Observer }?,
	viewport: Viewport.Viewport?,
	now: (() -> number)?,
	wait: ((seconds: number) -> ())?,
}

export type Checkpoint = { name: string, at: number, image: Reply.Image?, detail: string?, late: boolean? }

export type ClipRecord = {
	name: string,
	from: string,
	to: string,
	leadSeconds: number,
	tailSeconds: number,
	status: "completed" | "partial" | "failed" | "skipped",
	path: string?,
	recordingId: string?,
	startedAt: number?,
	stoppedAt: number?,
	seconds: number?,
	warnings: { string },
	detail: string?,
}

export type Outcome = {
	status: "done" | "faulted" | "timed_out" | "refused",
	detail: string?,
	checkpoints: { Checkpoint },
	missing: { string },
	result: string?,
	console: string?,
	stopped: boolean,
	reset: boolean,
	clips: { ClipRecord },
	observations: { Observation },
	warnings: { string },
}

type Active = { record: ClipRecord, stopAt: number? }

type State = {
	checkpoint: string?,
	held: boolean,
	done: boolean,
	holds: { string },
	refused: string?,
	failure: string?,
}

local describe = Observers.describe

local function decodeState(text: string?): State?
	local parsed, value = pcall(Wire.parse, text or "")
	if not parsed or type(value) ~= "table" then
		return nil
	end
	local fields = Wire.record(value)
	local function named(raw: unknown): string?
		return if type(raw) == "string" and raw ~= "" then raw else nil
	end
	local checkpoint = named(fields.checkpoint)
	local read, holds = pcall(Shape.copyStrings, if fields.holds == nil then {} else fields.holds, "holds")
	if not read then
		return nil
	end
	if checkpoint ~= nil then
		table.insert(holds, checkpoint)
	end
	return {
		checkpoint = checkpoint,
		held = fields.held == true,
		done = fields.done == true,
		holds = holds,
		refused = named(fields.refused),
		failure = named(fields.failure),
	}
end

local DEFAULT_LEAD_SECONDS = 1
local DEFAULT_TAIL_SECONDS = 2
local LAST_READ_SECONDS = 30

local function sanitize(name: string): string
	return (string.gsub(name, "[^%w_.-]", "_"))
end

local function stem(index: number, name: string): string
	return ("%02d-%s"):format(index, sanitize(name))
end

local function planClips(requests: { read [number]: Clip }?): ({ ClipRecord }?, string?)
	local records: { ClipRecord } = {}
	local names: { [string]: boolean } = {}
	local starts: { [string]: boolean } = {}
	for index, request in requests or {} do
		local from = request.from
		local to = request.to or from
		if type(from) ~= "string" or from == "" or type(to) ~= "string" or to == "" then
			return nil, ("clip %d needs non-empty from and to checkpoint names"):format(index)
		end
		local lead = request.leadSeconds or DEFAULT_LEAD_SECONDS
		local tail = request.tailSeconds or DEFAULT_TAIL_SECONDS
		if not (lead >= 0 and lead < math.huge and tail >= 0 and tail < math.huge) then
			return nil, ("clip %d needs finite, non-negative leadSeconds and tailSeconds"):format(index)
		end
		local name = sanitize(request.name or (if to == from then from else from .. "-" .. to))
		if names[string.lower(name)] then
			return nil, ("clip name %s is used twice, ignoring case"):format(name)
		end
		if starts[from] then
			return nil, ("two clips start at checkpoint %s"):format(from)
		end
		names[string.lower(name)], starts[from] = true, true
		local record: ClipRecord = {
			name = name,
			from = from,
			to = to,
			leadSeconds = lead,
			tailSeconds = tail,
			status = "skipped",
			warnings = {},
		}
		table.insert(records, record)
	end
	return records, nil
end

local function drive(session: Session, options: Options): Outcome
	local context = options.context or "Client"
	local now = options.now or os.clock
	local wait = options.wait or function(seconds: number)
		task.wait(seconds)
	end
	local deadline = now() + (options.deadlineSeconds or 600)
	local pollSeconds = options.pollSeconds or 0.5
	local outcome: Outcome = {
		status = "faulted",
		checkpoints = {},
		missing = {},
		stopped = false,
		reset = false,
		clips = {},
		observations = {},
		warnings = {},
	}
	local reader: Observers.Reader = { execute = session.execute, now = now, pageBytes = options.pageBytes or 60000 }
	local observing: Observers.Set? = nil
	local played, lost = false, false
	local seen: { [string]: boolean } = {}
	local named: { string } = {}
	local latest: State? = nil
	local playing = false
	local configured: Viewport.Viewport? = nil
	local scalingMode: string? = nil
	local resetNeeded = false
	local starts: { [string]: ClipRecord } = {}
	local active: Active? = nil
	local clipDirectory = options.directory .. "/clips"

	local function warn(record: ClipRecord, detail: string)
		record.detail = record.detail or detail
		table.insert(outcome.warnings, ("clip %s: %s"):format(record.name, detail))
	end

	local function stopClip(early: string?)
		local current = active
		if current == nil then
			return
		end
		active = nil
		local record = current.record
		local video = session.video
		if video == nil then
			return
		end
		local stopped = video(false, { directory = clipDirectory, stem = record.name })
		local stoppedAt = now()
		record.stoppedAt = stoppedAt
		record.seconds = stoppedAt - (record.startedAt or stoppedAt)
		local saved = stopped.video
		if not stopped.ok or saved == nil then
			record.status = "failed"
			warn(record, describe("stop recording", stopped))
			return
		end
		record.path = saved.reference
		record.recordingId = saved.recordingId
		record.warnings = saved.warnings
		for _, warning in saved.warnings do
			table.insert(outcome.warnings, ("clip %s: %s"):format(record.name, warning))
		end
		record.status = saved.status
		if saved.status ~= "completed" then
			warn(record, "the capture ended early with status " .. saved.status)
		end
		if early ~= nil then
			record.status = "partial"
			warn(record, early)
		end
	end

	local function startClip(name: string)
		local record = starts[name]
		if record == nil then
			return
		end
		local current = active
		if current ~= nil then
			warn(record, "clip " .. current.record.name .. " was still recording")
			return
		end
		local video = session.video
		if video == nil then
			record.status = "failed"
			warn(record, "the session cannot record video")
			return
		end
		local started = video(true, nil)
		if not started.ok then
			record.status = "failed"
			warn(record, describe("start recording", started))
			if started.delivery == "possibly_sent" and not started.sessionLost then
				video(false, nil)
			end
			return
		end
		record.startedAt = now()
		active = { record = record, stopAt = nil }
		local lead = math.min(record.leadSeconds, deadline - now())
		if lead > 0 then
			wait(lead)
		end
	end

	local function released(name: string)
		local current = active
		if current ~= nil and current.stopAt == nil and current.record.to == name then
			current.stopAt = now() + current.record.tailSeconds
			if current.record.tailSeconds <= 0 then
				stopClip(nil)
			end
		end
	end

	local function stopIfDue()
		local current = active
		if current ~= nil and current.stopAt ~= nil and now() >= current.stopAt then
			stopClip(nil)
		end
	end

	local function lastReads(): number
		return math.max(deadline, now() + LAST_READ_SECONDS)
	end

	local function tooLate(current: State): string?
		local first = named[1]
		if current.done then
			return "the scenario had finished"
		elseif first ~= nil and not (current.held and current.checkpoint == first) then
			return ("the hold at %s had ended"):format(first)
		end
		return nil
	end

	local function recordMissed()
		local last = latest
		for _, name in named do
			if seen[name] then
				continue
			end
			local held = last ~= nil and last.held and last.checkpoint == name
			local detail = if held
				then "the run ended before the driver captured it"
				else "its hold ended before the driver captured it"
			table.insert(outcome.checkpoints, {
				name = name,
				at = now(),
				detail = detail,
				late = if held then nil else true,
			})
			table.insert(outcome.warnings, ("checkpoint %s: %s"):format(name, detail))
		end
	end

	local function body()
		local planned, invalid = planClips(options.clips)
		if planned == nil then
			outcome.detail = invalid
			return
		end
		local observations, problem = Observers.plan(options.observers, context, sanitize)
		if observations == nil then
			outcome.detail = problem
			return
		end
		outcome.clips, outcome.observations = planned, observations
		for _, record in planned do
			starts[record.from] = record
		end
		local observers = Observers.create(options.observers or {}, observations, reader, {
			context = context,
			warn = function(line: string)
				table.insert(outcome.warnings, line)
			end,
		})
		observing = observers
		if options.viewport then
			local view = options.viewport
			local code = Viewport.source(view)
			configured = view
			if view.scalingMode ~= nil then
				local current = session.execute("Edit", Viewport.scaling(view))
				scalingMode = if current.ok then Viewport.scalingMode(current.text) else nil
				if scalingMode == nil then
					outcome.detail = if current.ok
						then "viewport scaling mode is unknown: " .. tostring(current.text)
						else describe("viewport scaling mode", current)
					return
				end
			end
			local reply = session.execute("Edit", code)
			if not reply.ok or reply.text ~= Viewport.marker(view) then
				outcome.detail = if reply.ok
					then "viewport readback mismatch: " .. tostring(reply.text)
					else describe("viewport", reply)
				return
			end
		end
		resetNeeded = true
		if options.arm ~= nil then
			local armed = session.execute("Edit", options.arm)
			if not armed.ok then
				outcome.detail = describe("arm", armed)
				return
			end
		end
		playing = true
		local started = session.play(true)
		if not started.ok then
			outcome.detail = describe("start play", started)
			playing = started.delivery == "possibly_sent"
			return
		end
		played = true
		local state: State? = nil
		local lastProblem: string? = nil
		local notInstalled: string? = nil
		while now() < deadline do
			stopIfDue()
			local polled = session.execute(context, options.poll)
			if polled.sessionLost == true then
				lost = true
				outcome.detail = describe("poll", polled)
				return
			end
			state = if polled.ok then decodeState(polled.text) else nil
			if state == nil then
				lastProblem = if polled.ok then "unreadable poll: " .. (polled.text or "") else describe("poll", polled)
			end
			local current = state
			latest = current or latest
			if current ~= nil and current.refused ~= nil then
				outcome.status = "refused"
				outcome.detail = "the scenario refused: " .. current.refused
				return
			end
			if current ~= nil and current.failure ~= nil then
				outcome.detail = "the scenario failed: " .. current.failure
				return
			end
			for _, name in if current ~= nil then current.holds else {} do
				if table.find(named, name) == nil then
					table.insert(named, name)
				end
			end
			local blocked: Observers.Blocked? = nil
			if current ~= nil then
				blocked = observers.install(tooLate(current))
				notInstalled = if blocked ~= nil then blocked.detail else nil
				if blocked ~= nil and blocked.lost then
					lost = true
					outcome.detail = blocked.detail
					return
				end
			end
			if
				current ~= nil
				and blocked == nil
				and current.held
				and current.checkpoint ~= nil
				and not seen[current.checkpoint]
			then
				local name = current.checkpoint
				seen[name] = true
				local row: Checkpoint = { name = name, at = now() }
				local image = session.capture {
					directory = options.directory,
					stem = stem(#outcome.checkpoints + 1, name),
				}
				if image.ok then
					row.image = image.artifact
				else
					row.detail = describe("capture", image)
				end
				table.insert(outcome.checkpoints, row)
				local gone = observers.read(name, deadline)
				if gone ~= nil then
					lost = true
					outcome.detail = gone.detail
					return
				end
				startClip(name)
				local release = session.execute(context, options.release(name))
				if not release.ok then
					lost = release.sessionLost == true
					outcome.detail = describe("release " .. name, release)
					return
				end
				if release.text == Readback.LATE .. name then
					row.late = true
					table.insert(
						outcome.warnings,
						("checkpoint %s: the hold ended before the driver released it"):format(name)
					)
				end
				released(name)
			elseif current ~= nil and current.done then
				local pending = active
				if pending ~= nil and pending.stopAt ~= nil then
					local remaining = math.min(pending.stopAt, deadline) - now()
					if remaining > 0 then
						wait(remaining)
					end
					stopClip(nil)
				end
				break
			else
				local pending = active
				local stopAt = if pending ~= nil then pending.stopAt else nil
				wait(if stopAt ~= nil then math.max(0, math.min(pollSeconds, stopAt - now())) else pollSeconds)
			end
		end
		if state == nil or not state.done then
			local cause = notInstalled or lastProblem
			outcome.status = "timed_out"
			outcome.detail = "the scenario did not finish before its deadline"
				.. if cause ~= nil then "; last " .. cause else ""
			return
		end
		if options.result ~= nil then
			local text, unread = Observers.pages(reader, context, options.result, "result", lastReads())
			if text == nil then
				outcome.detail = unread
				return
			end
			outcome.result = text
		end
		outcome.status = "done"
	end

	local ran, thrown: unknown = pcall(body)
	if not ran then
		outcome.status = "faulted"
		outcome.detail = "checkpoint drive raised: " .. tostring(thrown)
	end
	recordMissed()
	local unfinished = active
	if unfinished ~= nil then
		local early = if unfinished.stopAt == nil
			then ("end checkpoint %s did not pause"):format(unfinished.record.to)
			else "the run ended before the tail finished"
		local stoppedClip, stopProblem: unknown = pcall(stopClip, early)
		if not stoppedClip then
			unfinished.record.status = "failed"
			warn(unfinished.record, "stop recording raised: " .. tostring(stopProblem))
		end
	end
	for _, record in outcome.clips do
		if record.status == "skipped" and record.detail == nil then
			warn(record, ("start checkpoint %s did not pause"):format(record.from))
		end
	end
	local observers = observing
	if observers ~= nil then
		if played and not lost then
			lost = observers.read(nil, lastReads()) ~= nil
		end
		observers.settle(if not played then "Play did not start" elseif lost then "the session was lost" else nil)
	end
	local function cleanup(label: string, work: () -> Attach.Response, expected: string?): boolean
		local ok, response = pcall(work)
		if ok and response.ok and (expected == nil or response.text == expected) then
			return true
		end
		local detail = if ok then describe(label, response) else label .. " raised: " .. tostring(response)
		if outcome.status == "done" then
			outcome.status, outcome.detail = "faulted", detail
		else
			table.insert(outcome.warnings, detail)
		end
		return false
	end
	local read, console = pcall(session.console)
	if read and console.ok then
		outcome.console = console.text
	elseif not read then
		table.insert(outcome.warnings, "console raised: " .. tostring(console))
	end
	outcome.stopped = not playing or cleanup("stop play", function()
		return session.play(false)
	end, nil)
	local reset, view = options.reset, configured
	outcome.reset = reset == nil
		or not resetNeeded
		or (outcome.stopped and cleanup("reset", function()
			return session.execute("Edit", reset)
		end, nil))
	if view then
		local restored = outcome.stopped
			and cleanup("viewport reset", function()
				return session.execute("Edit", Viewport.reset(view, scalingMode))
			end, "viewport-reset")
		outcome.reset = outcome.reset and restored
	end
	for _, name in options.expected or {} do
		if not seen[name] then
			table.insert(outcome.missing, name)
		end
	end
	return outcome
end

return { drive = drive, sanitize = sanitize }
