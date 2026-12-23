--!strict

local Shape = require "../core/shape"
local Readback = require "./scenario-readback"
local Attach = require "./studio-attach"
local Common = require "./studio-common"
local Observers = require "./studio-observers"
local Reply = require "./studio-reply"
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
type State =
	{ checkpoint: string?, held: boolean, done: boolean, holds: { string }, refused: string?, failure: string? }

local describe, sanitize = Common.describe, Common.sanitize

local function decodeState(text: string?): State?
	local fields = Common.parseRecord(text or "")
	if fields == nil then
		return nil
	end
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

local function planClips(requests: { read [number]: Clip }?): ({ ClipRecord }?, string?)
	local records: { ClipRecord }, names: { [string]: boolean }, starts: { [string]: boolean } = {}, {}, {}
	for i, req in requests or {} do
		local from, to = req.from, req.to or req.from
		if type(from) ~= "string" or from == "" or type(to) ~= "string" or to == "" then
			return nil, ("clip %d needs non-empty from and to checkpoint names"):format(i)
		end
		local lead, tail = req.leadSeconds or 1, req.tailSeconds or 2
		if not (lead >= 0 and lead < math.huge and tail >= 0 and tail < math.huge) then
			return nil, ("clip %d needs finite, non-negative leadSeconds and tailSeconds"):format(i)
		end
		local name = sanitize(req.name or (if to == from then from else from .. "-" .. to))
		local lower = string.lower(name)
		if names[lower] then
			return nil, ("clip name %s is used twice, ignoring case"):format(name)
		elseif starts[from] then
			return nil, ("two clips start at checkpoint %s"):format(from)
		end
		names[lower], starts[from] = true, true
		local rec: ClipRecord = {
			name = name,
			from = from,
			to = to,
			leadSeconds = lead,
			tailSeconds = tail,
			status = "skipped",
			warnings = {},
		}
		table.insert(records, rec)
	end
	return records, nil
end

local function drive(session: Session, options: Options): Outcome
	local context, now, wait = options.context or "Client", options.now or os.clock, options.wait or Common.wait
	local deadline, pollSeconds = now() + (options.deadlineSeconds or 600), options.pollSeconds or 0.5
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
	local observing: Observers.Set?, latest: State?, configured: Viewport.Viewport?, scalingMode: string?, active: Active? =
		nil, nil, nil, nil, nil
	local played, lost, playing, resetNeeded = false, false, false, false
	local seen: { [string]: boolean }, namedSet: { [string]: boolean }, named: { string } = {}, {}, {}
	local starts: { [string]: ClipRecord }, clipDir = {}, options.directory .. "/clips"

	local function warn(rec: ClipRecord, detail: string)
		rec.detail = rec.detail or detail
		table.insert(outcome.warnings, ("clip %s: %s"):format(rec.name, detail))
	end

	local function failClip(rec: ClipRecord, detail: string)
		rec.status = "failed"
		warn(rec, detail)
	end

	local function stopClip(early: string?)
		local cur = active
		active = nil
		local video = session.video
		if cur == nil or video == nil then
			return
		end
		local rec = cur.record
		local stopped = video(false, { directory = clipDir, stem = rec.name })
		local at = now()
		rec.stoppedAt, rec.seconds = at, at - (rec.startedAt or at)
		local saved = stopped.video
		if not stopped.ok or saved == nil then
			failClip(rec, describe("stop recording", stopped))
			return
		end
		rec.path, rec.recordingId, rec.warnings, rec.status =
			saved.reference, saved.recordingId, saved.warnings, saved.status
		for _, w in saved.warnings do
			table.insert(outcome.warnings, ("clip %s: %s"):format(rec.name, w))
		end
		if saved.status ~= "completed" then
			warn(rec, "the capture ended early with status " .. saved.status)
		end
		if early ~= nil then
			rec.status = "partial"
			warn(rec, early)
		end
	end

	local function startClip(name: string)
		local rec = starts[name]
		if rec == nil then
			return
		end
		local cur = active
		if cur ~= nil then
			warn(rec, "clip " .. cur.record.name .. " was still recording")
			return
		end
		local video = session.video
		if video == nil then
			failClip(rec, "the session cannot record video")
			return
		end
		local started = video(true, nil)
		if not started.ok then
			failClip(rec, describe("start recording", started))
			if started.delivery == "possibly_sent" and not started.sessionLost then
				video(false, nil)
			end
			return
		end
		rec.startedAt, active = now(), { record = rec, stopAt = nil }
		local lead = math.min(rec.leadSeconds, deadline - now())
		if lead > 0 then
			wait(lead)
		end
	end

	local function lastReads(): number
		return math.max(deadline, now() + 30)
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
		for _, rec in planned do
			starts[rec.from] = rec
		end
		local observers = Observers.create(options.observers or {}, observations, reader, {
			context = context,
			warn = function(line: string)
				table.insert(outcome.warnings, line)
			end,
		})
		observing = observers
		local view = options.viewport
		if view ~= nil then
			local code = Viewport.source(view)
			configured = view
			if view.scalingMode ~= nil then
				local cur = session.execute("Edit", Viewport.scaling(view))
				scalingMode = if cur.ok then Viewport.scalingMode(cur.text) else nil
				if scalingMode == nil then
					outcome.detail = if cur.ok
						then "viewport scaling mode is unknown: " .. tostring(cur.text)
						else describe("viewport scaling mode", cur)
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
			outcome.detail, playing = describe("start play", started), started.delivery == "possibly_sent"
			return
		end
		played = true
		local state: State?, lastProblem: string?, notInstalled: string? = nil, nil, nil
		while now() < deadline do
			local curActive = active
			if curActive ~= nil and curActive.stopAt ~= nil and now() >= curActive.stopAt then
				stopClip(nil)
			end
			local polled = session.execute(context, options.poll)
			if polled.sessionLost == true then
				lost, outcome.detail = true, describe("poll", polled)
				return
			end
			state = if polled.ok then decodeState(polled.text) else nil
			if state == nil then
				lastProblem = if polled.ok then "unreadable poll: " .. (polled.text or "") else describe("poll", polled)
			end
			local current = state
			latest = current or latest
			if current ~= nil and current.refused ~= nil then
				outcome.status, outcome.detail = "refused", "the scenario refused: " .. current.refused
				return
			elseif current ~= nil and current.failure ~= nil then
				outcome.detail = "the scenario failed: " .. current.failure
				return
			end
			local blocked: Observers.Blocked? = nil
			if current ~= nil then
				for _, name in current.holds do
					if not namedSet[name] then
						namedSet[name] = true
						table.insert(named, name)
					end
				end
				local first = named[1]
				local late: string? = if current.done
					then "the scenario had finished"
					elseif
						first ~= nil and not (current.held and current.checkpoint == first)
					then ("the hold at %s had ended"):format(first)
					else nil
				blocked = observers.install(late)
				notInstalled = if blocked ~= nil then blocked.detail else nil
				if blocked ~= nil and blocked.lost then
					lost, outcome.detail = true, blocked.detail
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
				local img = session.capture {
					directory = options.directory,
					stem = ("%02d-%s"):format(#outcome.checkpoints + 1, sanitize(name)),
				}
				if img.ok then
					row.image = img.artifact
				else
					row.detail = describe("capture", img)
				end
				table.insert(outcome.checkpoints, row)
				local gone = observers.read(name, deadline)
				if gone ~= nil then
					lost, outcome.detail = true, gone.detail
					return
				end
				startClip(name)
				local release = session.execute(context, options.release(name))
				if not release.ok then
					lost, outcome.detail = release.sessionLost == true, describe("release " .. name, release)
					return
				end
				if release.text == Readback.LATE .. name then
					row.late = true
					table.insert(
						outcome.warnings,
						("checkpoint %s: the hold ended before the driver released it"):format(name)
					)
				end
				local running = active
				if running ~= nil and running.stopAt == nil and running.record.to == name then
					running.stopAt = now() + running.record.tailSeconds
					if running.record.tailSeconds <= 0 then
						stopClip(nil)
					end
				end
			elseif current ~= nil and current.done then
				local pending = active
				if pending ~= nil and pending.stopAt ~= nil then
					local rem = math.min(pending.stopAt, deadline) - now()
					if rem > 0 then
						wait(rem)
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
				.. (if cause ~= nil then "; last " .. cause else "")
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
		outcome.status, outcome.detail = "faulted", "checkpoint drive raised: " .. tostring(thrown)
	end
	for _, name in named do
		if not seen[name] then
			local held = latest ~= nil and latest.held and latest.checkpoint == name
			local detail = if held
				then "the run ended before the driver captured it"
				else "its hold ended before the driver captured it"
			table.insert(
				outcome.checkpoints,
				{ name = name, at = now(), detail = detail, late = if held then nil else true }
			)
			table.insert(outcome.warnings, ("checkpoint %s: %s"):format(name, detail))
		end
	end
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
	for _, rec in outcome.clips do
		if rec.status == "skipped" and rec.detail == nil then
			warn(rec, ("start checkpoint %s did not pause"):format(rec.from))
		end
	end
	local obsSet = observing
	if obsSet ~= nil then
		if played and not lost then
			lost = obsSet.read(nil, lastReads()) ~= nil
		end
		obsSet.settle(if not played then "Play did not start" elseif lost then "the session was lost" else nil)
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
