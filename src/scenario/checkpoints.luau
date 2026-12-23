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
export type Attributes = { read get: (name: string) -> unknown, read set: (name: string, value: unknown) -> () }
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

local FIELDS: Fields = table.freeze {
	STATE_ATTRIBUTE = "VerifyCheckpointState",
	HELD_STATE = "held",
	RUNNING_STATE = "running",
	CHECKPOINT_ATTRIBUTE = "VerifyCheckpoint",
	LAST_CHECKPOINT_ATTRIBUTE = "VerifyCheckpointReleased",
	ACK_ATTRIBUTE = "VerifyCheckpointAck",
	FAILURE_ATTRIBUTE = "VerifyCheckpointFailure",
	HOLD_ATTRIBUTE = "VerifyCheckpointHold",
}

local function bounded(v: number, label: string): number
	assert(v > 0 and v < math.huge, label .. " must be positive and finite")
	return v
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
	local fields, attributes, clock = options.fields or FIELDS, options.attributes, options.clock
	local running = fields.RUNNING_STATE or "running"
	local failureAttr = fields.FAILURE_ATTRIBUTE or "VerifyCheckpointFailure"
	local holdAttr = fields.HOLD_ATTRIBUTE or "VerifyCheckpointHold"
	local defaultTimeout = bounded(options.timeoutSeconds or 30, "checkpoint timeout")
	local pollSeconds = bounded(options.pollSeconds or 0.05, "checkpoint poll interval")
	assert(fields.HELD_STATE ~= running, "held and running states must differ")
	local seen: { [string]: boolean } = {}
	local releases: { Release } = {}
	local current: string?, closed, heldAt: number?, heldSeconds = nil, false, nil, 0
	for _, name in { fields.CHECKPOINT_ATTRIBUTE, fields.LAST_CHECKPOINT_ATTRIBUTE, failureAttr } do
		if attributes.get(name) ~= nil then
			attributes.set(name, nil)
		end
	end
	local holds = 0
	while attributes.get(holdAttr .. holds + 1) ~= nil do
		holds += 1
		attributes.set(holdAttr .. holds, nil)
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
			holds += 1
			attributes.set(holdAttr .. holds, name)
			attributes.set(fields.CHECKPOINT_ATTRIBUTE, name)
			attributes.set(fields.STATE_ATTRIBUTE, fields.HELD_STATE)
			local deadline = clock.now() + timeout
			while true do
				if attributes.get(fields.ACK_ATTRIBUTE) == name then
					outcome = "acknowledged"
					return
				elseif closed then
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
			pcall(attributes.set, failureAttr, ("the hold at %s failed: %s"):format(name, tostring(failure)))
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
		elseif not released then
			error(releaseFailure, 0)
		end
		releases[#releases + 1] = { name = name, outcome = outcome }
		if options.onRelease then
			options.onRelease(name, outcome)
		end
		return outcome
	end

	local function hold(name: string, timeoutSeconds: number?): Outcome
		assert(name ~= "", "a checkpoint needs a name")
		assert(current == nil, "checkpoint " .. tostring(current) .. " is still held")
		assert(not seen[name], "checkpoint " .. name .. " was already held in this run")
		seen[name] = true
		if closed then
			releases[#releases + 1] = { name = name, outcome = "closed" }
			return "closed"
		end
		local timeout = bounded(timeoutSeconds or defaultTimeout, "checkpoint timeout")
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
			for i, r in releases do
				copy[i] = table.clone(r)
			end
			return copy
		end,
		unacknowledged = function(): { string }
			local names: { string } = {}
			for _, r in releases do
				if r.outcome ~= "acknowledged" then
					names[#names + 1] = r.name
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
