--!strict

export type Fields = {
	read STATE_ATTRIBUTE: string,
	read HELD_STATE: string,
	read RUNNING_STATE: string,
	read CHECKPOINT_ATTRIBUTE: string,
	read LAST_CHECKPOINT_ATTRIBUTE: string,
	read ACK_ATTRIBUTE: string,
}
export type Attributes = {
	read get: (name: string) -> unknown,
	read set: (name: string, value: unknown) -> (),
}
export type Holder<T> = {
	read GetAttribute: (self: T, name: string) -> unknown,
	read SetAttribute: (self: T, name: string, value: unknown) -> (),
}
export type Outcome = "acknowledged" | "timed_out" | "closed"
export type Options = {
	attributes: Attributes,
	now: () -> number,
	wait: (seconds: number) -> (),
	fields: Fields?,
	timeoutSeconds: number?,
	pollSeconds: number?,
	onHold: ((name: string) -> ())?,
	onRelease: ((name: string, outcome: Outcome) -> ())?,
}
export type Emitter = {
	hold: (name: string, timeoutSeconds: number?) -> Outcome,
	holding: () -> string?,
	passed: () -> { string },
	close: () -> (),
}

local FIELDS: Fields = table.freeze {
	STATE_ATTRIBUTE = "VerifyCheckpointState",
	HELD_STATE = "held",
	RUNNING_STATE = "running",
	CHECKPOINT_ATTRIBUTE = "VerifyCheckpoint",
	LAST_CHECKPOINT_ATTRIBUTE = "VerifyCheckpointPassed",
	ACK_ATTRIBUTE = "VerifyCheckpointAck",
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
	local attributes = options.attributes
	local defaultTimeout = bounded(options.timeoutSeconds or DEFAULT_TIMEOUT_SECONDS, "checkpoint timeout")
	local pollSeconds = bounded(options.pollSeconds or DEFAULT_POLL_SECONDS, "checkpoint poll interval")
	assert(fields.HELD_STATE ~= fields.RUNNING_STATE, "held and running states must differ")
	local seen: { [string]: boolean } = {}
	local order: { string } = {}
	local current: string? = nil
	local closed = false

	local function release(name: string)
		attributes.set(fields.LAST_CHECKPOINT_ATTRIBUTE, name)
		attributes.set(fields.STATE_ATTRIBUTE, fields.RUNNING_STATE)
		current = nil
	end

	local function hold(name: string, timeoutSeconds: number?): Outcome
		assert(name ~= "", "a checkpoint needs a name")
		assert(current == nil, "checkpoint " .. tostring(current) .. " is still held")
		assert(not seen[name], "checkpoint " .. name .. " was already held in this run")
		if closed then
			return "closed"
		end
		local timeout = bounded(timeoutSeconds or defaultTimeout, "checkpoint timeout")
		seen[name] = true
		table.insert(order, name)
		current = name
		attributes.set(fields.ACK_ATTRIBUTE, nil)
		attributes.set(fields.CHECKPOINT_ATTRIBUTE, name)
		attributes.set(fields.STATE_ATTRIBUTE, fields.HELD_STATE)
		local outcome: Outcome = "timed_out"
		local ok, failure: unknown = pcall(function()
			if options.onHold then
				options.onHold(name)
			end
			local deadline = options.now() + timeout
			while true do
				if attributes.get(fields.ACK_ATTRIBUTE) == name then
					outcome = "acknowledged"
					return
				end
				if closed then
					outcome = "closed"
					return
				end
				local remaining = deadline - options.now()
				if remaining <= 0 then
					return
				end
				options.wait(math.min(pollSeconds, remaining))
			end
		end)
		local released, releaseFailure: unknown = pcall(release, name)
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
		if options.onRelease then
			options.onRelease(name, outcome)
		end
		return outcome
	end

	return {
		hold = hold,
		holding = function(): string?
			return current
		end,
		passed = function(): { string }
			return table.clone(order)
		end,
		close = function()
			closed = true
		end,
	}
end

return table.freeze { FIELDS = FIELDS, new = new, attributesOf = attributesOf }
