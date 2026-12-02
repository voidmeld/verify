--!strict

local task = require "@std/task"
local Attach = require "./studio-attach"
local Reply = require "./studio-reply"
local Wire = require "./wire"

export type Session = {
	execute: (datamodel: string, code: string) -> Attach.Response,
	play: (start: boolean) -> Attach.Response,
	capture: (options: Attach.CaptureOptions?) -> Attach.Response,
	console: () -> Attach.Response,
}

export type Options = {
	directory: string,
	poll: string,
	release: (checkpoint: string) -> string,
	arm: string?,
	result: ((offset: number, size: number) -> string)?,
	reset: string?,
	context: string?,
	expected: { string }?,
	deadlineSeconds: number?,
	pollSeconds: number?,
	pageBytes: number?,
}

export type Checkpoint = { name: string, at: number, image: Reply.Image?, detail: string? }

export type Outcome = {
	status: "done" | "faulted" | "timed_out" | "refused",
	detail: string?,
	checkpoints: { Checkpoint },
	missing: { string },
	result: string?,
	console: string?,
	stopped: boolean,
	reset: boolean,
}

type State = { checkpoint: string?, held: boolean, done: boolean, refused: string? }

local function describe(label: string, response: Attach.Response): string
	return ("%s: %s (%s)"):format(label, response.detail or "failed", response.delivery)
end

local function decodeState(text: string?): State?
	local parsed, value = pcall(Wire.parse, text or "")
	if not parsed or type(value) ~= "table" then
		return nil
	end
	local fields = Wire.record(value)
	local checkpoint = fields.checkpoint
	local refused = fields.refused
	return {
		checkpoint = if type(checkpoint) == "string" and checkpoint ~= "" then checkpoint else nil,
		held = fields.held == true,
		done = fields.done == true,
		refused = if type(refused) == "string" and refused ~= "" then refused else nil,
	}
end

local function stem(index: number, name: string): string
	return ("%02d-%s"):format(index, (string.gsub(name, "[^%w_.-]", "_")))
end

local function readResult(
	session: Session,
	context: string,
	page: (number, number) -> string,
	size: number
): (string?, string?)
	local chunks: { string } = {}
	local offset = 1
	while true do
		local response = session.execute(context, page(offset, size))
		if not response.ok then
			return nil, describe("result", response)
		end
		local text = response.text or ""
		table.insert(chunks, text)
		if #text < size then
			return table.concat(chunks), nil
		end
		offset += size
	end
end

local function drive(session: Session, options: Options): Outcome
	local context = options.context or "Client"
	local deadline = os.clock() + (options.deadlineSeconds or 600)
	local pollSeconds = options.pollSeconds or 0.5
	local outcome: Outcome = {
		status = "faulted",
		checkpoints = {},
		missing = {},
		stopped = false,
		reset = false,
	}
	local seen: { [string]: boolean } = {}
	local playing = false

	local function body()
		if options.arm ~= nil then
			local armed = session.execute("Edit", options.arm)
			if not armed.ok then
				outcome.detail = describe("arm", armed)
				return
			end
		end
		local started = session.play(true)
		if not started.ok then
			outcome.detail = describe("start play", started)
			playing = started.delivery == "possibly_sent"
			return
		end
		playing = true
		local state: State? = nil
		local lastProblem: string? = nil
		while os.clock() < deadline do
			local polled = session.execute(context, options.poll)
			if polled.sessionLost == true then
				outcome.detail = describe("poll", polled)
				return
			end
			state = if polled.ok then decodeState(polled.text) else nil
			if state == nil then
				lastProblem = if polled.ok then "unreadable poll: " .. (polled.text or "") else describe("poll", polled)
			end
			local current = state
			if current ~= nil and current.refused ~= nil then
				outcome.status = "refused"
				outcome.detail = "the scenario refused: " .. current.refused
				return
			end
			if current ~= nil and current.held and current.checkpoint ~= nil and not seen[current.checkpoint] then
				local name = current.checkpoint
				seen[name] = true
				local row: Checkpoint = { name = name, at = os.clock() }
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
				local released = session.execute(context, options.release(name))
				if not released.ok then
					outcome.detail = describe("release " .. name, released)
					return
				end
			elseif current ~= nil and current.done then
				break
			else
				task.wait(pollSeconds)
			end
		end
		if state == nil or not state.done then
			outcome.status = "timed_out"
			outcome.detail = "the scenario did not finish before its deadline"
				.. if lastProblem ~= nil then "; last " .. lastProblem else ""
			return
		end
		if options.result ~= nil then
			local text, problem = readResult(session, context, options.result, options.pageBytes or 60000)
			if text == nil then
				outcome.detail = problem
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
	local console = session.console()
	outcome.console = if console.ok then console.text else nil
	if playing then
		local stopped = session.play(false)
		outcome.stopped = stopped.ok
		if not stopped.ok and outcome.status == "done" then
			outcome.status = "faulted"
			outcome.detail = describe("stop play", stopped)
		end
	else
		outcome.stopped = true
	end
	if options.reset ~= nil and outcome.stopped then
		local reset = session.execute("Edit", options.reset)
		outcome.reset = reset.ok
		if not reset.ok and outcome.status == "done" then
			outcome.status = "faulted"
			outcome.detail = describe("reset", reset)
		end
	else
		outcome.reset = options.reset == nil
	end
	for _, name in options.expected or {} do
		if not seen[name] then
			table.insert(outcome.missing, name)
		end
	end
	return outcome
end

return { drive = drive }
