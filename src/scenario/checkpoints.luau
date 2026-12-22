--!strict

local Wait = require "../core/wait"

export type Fields = {
	read STATE_ATTRIBUTE: string,
	read HELD_STATE: string,
	read CHECKPOINT_ATTRIBUTE: string,
	read LAST_CHECKPOINT_ATTRIBUTE: string,
	read ACK_ATTRIBUTE: string,
	read RUNNING_STATE: string?,
	read FAILURE_ATTRIBUTE: string?,
	read HOLD_ATTRIBUTE: string?,
}
export type Attributes = {
	read get: (name: string) -> unknown,
	read set: (name: string, value: unknown) -> (),
}
export type Holder<T> = {
	read GetAttribute: (self: T, name: string) -> unknown,
	read SetAttribute: (self: T, name: string, value: unknown) -> ...unknown,
}
export type Clock = Wait.Ops
export type Outcome = "acknowledged" | "timed_out" | "closed"
export type Release = { name: string, outcome: Outcome }
export type Options = {
	attributes: Attributes,
	clock: Clock,
	fields: Fields?,
	timeoutSeconds: number?,
	pollSeconds: number?,
	onHold: ((name: string) -> ())?,
	onRelease: ((name: string, outcome: Outcome) -> ())?,
}
export type Emitter = {
	hold: (name: string, timeoutSeconds: number?) -> Outcome,
	holding: () -> string?,
	released: () -> { Release },
	unacknowledged: () -> { string },
	activeNow: () -> number,
	close: () -> (),
}

local RUNNING = "running"
local FAILURE = "VerifyCheckpointFailure"
local HOLD = "VerifyCheckpointHold"
local FIELDS: Fields = table.freeze {
	STATE_ATTRIBUTE = "VerifyCheckpointState",
	HELD_STATE = "held",
	RUNNING_STATE = RUNNING,
	CHECKPOINT_ATTRIBUTE = "VerifyCheckpoint",
	LAST_CHECKPOINT_ATTRIBUTE = "VerifyCheckpointReleased",
	ACK_ATTRIBUTE = "VerifyCheckpointAck",
	FAILURE_ATTRIBUTE = FAILURE,
	HOLD_ATTRIBUTE = HOLD,
}
local DEFAULT_TIMEOUT_SECONDS = 30
local DEFAULT_POLL_SECONDS = 0.05

local function bounded(value: number, label: string): number
	assert(value > 0 and value < math.huge, label .. " must be positive and finite")
	return value
end

local function attributesOf<T>(holder: T & Holder<T>): Attributes
	return {
		get = function(name: string): unknown
			return holder.GetAttribute(holder, name)
		end,
		set = function(name: string, value: unknown)
			holder.SetAttribute(holder, name, value)
		end,
	}
end

local function new(options: Options): Emitter
	local fields = options.fields or FIELDS
	local attributes, clock = options.attributes, options.clock
	local running = fields.RUNNING_STATE or RUNNING
	local failureAttribute = fields.FAILURE_ATTRIBUTE or FAILURE
	local holdAttribute = fields.HOLD_ATTRIBUTE or HOLD
	local defaultTimeout = bounded(options.timeoutSeconds or DEFAULT_TIMEOUT_SECONDS, "checkpoint timeout")
	local pollSeconds = bounded(options.pollSeconds or DEFAULT_POLL_SECONDS, "checkpoint poll interval")
	assert(fields.HELD_STATE ~= running, "held and running states must differ")
	local seen: { [string]: boolean } = {}
	local releases: { Release } = {}
	local current: string? = nil
	local closed = false
	local heldAt: number? = nil
	local heldSeconds = 0
	for _, name in { fields.CHECKPOINT_ATTRIBUTE, fields.LAST_CHECKPOINT_ATTRIBUTE, failureAttribute } do
		if attributes.get(name) ~= nil then
			attributes.set(name, nil)
		end
	end
	local holds = 0
	while attributes.get(holdAttribute .. holds + 1) ~= nil do
		holds += 1
		attributes.set(holdAttribute .. holds, nil)
	end
	holds = 0

	local function pause(name: string, timeout: number): Outcome
		current = name
		local outcome: Outcome = "timed_out"
		local ok, failure: unknown = pcall(function()
			attributes.set(fields.ACK_ATTRIBUTE, nil)
			if options.onHold then
				options.onHold(name)
			end
			attributes.set(holdAttribute .. holds + 1, name)
			holds += 1
			attributes.set(fields.CHECKPOINT_ATTRIBUTE, name)
			attributes.set(fields.STATE_ATTRIBUTE, fields.HELD_STATE)
			local deadline = clock.now() + timeout
			while true do
				if attributes.get(fields.ACK_ATTRIBUTE) == name then
					outcome = "acknowledged"
					return
				end
				if closed then
					outcome = "closed"
					return
				end
				local remaining = deadline - clock.now()
				if remaining <= 0 then
					return
				end
				clock.sleep(math.min(pollSeconds, remaining))
			end
		end)
		current = nil
		if not ok then
			pcall(attributes.set, failureAttribute, ("the hold at %s failed: %s"):format(name, tostring(failure)))
		end
		local released, releaseFailure: unknown = pcall(function()
			attributes.set(fields.LAST_CHECKPOINT_ATTRIBUTE, name)
			attributes.set(fields.STATE_ATTRIBUTE, running)
		end)
		if not ok then
			error(
				tostring(failure)
					.. (if released then "" else "\ncheckpoint release failed: " .. tostring(releaseFailure)),
				0
			)
		end
		if not released then
			error(releaseFailure, 0)
		end
		table.insert(releases, { name = name, outcome = outcome })
		if options.onRelease then
			options.onRelease(name, outcome)
		end
		return outcome
	end

	local function hold(name: string, timeoutSeconds: number?): Outcome
		assert(name ~= "", "a checkpoint needs a name")
		assert(current == nil, "checkpoint " .. tostring(current) .. " is still held")
		assert(not seen[name], "checkpoint " .. name .. " was already held in this run")
		if closed then
			seen[name] = true
			local skipped: Release = { name = name, outcome = "closed" }
			table.insert(releases, skipped)
			return "closed"
		end
		local timeout = bounded(timeoutSeconds or defaultTimeout, "checkpoint timeout")
		seen[name] = true
		local outer = heldAt
		local began = outer or clock.now()
		heldAt = began
		local ok, result = pcall(pause, name, timeout)
		if outer == nil then
			heldSeconds += clock.now() - began
			heldAt = nil
		end
		if not ok then
			error(result, 0)
		end
		return result
	end

	return {
		hold = hold,
		holding = function(): string?
			return current
		end,
		released = function(): { Release }
			local copy: { Release } = {}
			for _, release in releases do
				table.insert(copy, table.clone(release))
			end
			return copy
		end,
		unacknowledged = function(): { string }
			local names: { string } = {}
			for _, release in releases do
				if release.outcome ~= "acknowledged" then
					table.insert(names, release.name)
				end
			end
			return names
		end,
		activeNow = function(): number
			return (heldAt or clock.now()) - heldSeconds
		end,
		close = function()
			closed = true
		end,
	}
end

return table.freeze { FIELDS = FIELDS, new = new, attributesOf = attributesOf }
