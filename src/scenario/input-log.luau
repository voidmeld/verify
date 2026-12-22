--!strict

local Player = require "./player"

export type Event = {
	read t: number,
	read kind: "key" | "gamepad" | "touch" | "mark" | "mouse" | "move" | "wheel" | "stick" | "trigger" | "finger",
	read code: string?,
	read button: string?,
	read x: number?,
	read y: number?,
	read down: boolean?,
	read name: string?,
	read delta: number?,
	read stick: string?,
	read trigger: string?,
	read value: number?,
	read id: number?,
	read phase: Player.Phase?,
}
export type Clock = Player.Clock
export type ReplayOptions = { read speed: number?, read onMark: ((name: string, t: number) -> ())? }
export type Replay = { dispatched: number, marks: { string }, released: { string }, seconds: number }
export type Recorder = { device: Player.Device, mark: (name: string) -> (), events: () -> { Event } }

local FORMAT = "verify-input-log"
local VERSION = 2
local SINCE: { [string]: number } = {
	key = 1,
	gamepad = 1,
	touch = 1,
	mark = 1,
	mouse = 2,
	move = 2,
	wheel = 2,
	stick = 2,
	trigger = 2,
	finger = 2,
}

local function record(value: unknown, line: number): { [string]: unknown }
	if type(value) ~= "table" then
		error(("input log line %d is not a JSON object"):format(line), 0)
	end
	local fields: { [string]: unknown } = {}
	for key, item in value do
		if type(key) == "string" then
			fields[key] = item
		end
	end
	return fields
end

local function text(fields: { [string]: unknown }, key: string, line: number): string
	local value = fields[key]
	if type(value) ~= "string" or value == "" then
		error(("input log line %d needs a non-empty %s"):format(line, key), 0)
	end
	return value
end

local function number(fields: { [string]: unknown }, key: string, line: number): number
	local value = fields[key]
	if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
		error(("input log line %d needs a finite %s"):format(line, key), 0)
	end
	return value
end

local function flag(fields: { [string]: unknown }, line: number): boolean
	local value = fields.down
	if type(value) ~= "boolean" then
		error(("input log line %d needs a boolean down"):format(line), 0)
	end
	return value
end

local function within(fields: { [string]: unknown }, key: string, line: number, low: number, high: number): number
	local value = number(fields, key, line)
	if value < low or value > high then
		error(("input log line %d needs %s from %d to %d"):format(line, key, low, high), 0)
	end
	return value
end

local function button(fields: { [string]: unknown }, line: number): Player.Button
	local value = fields.button
	if value ~= "left" and value ~= "right" and value ~= "middle" then
		error(("input log line %d needs a button of left, right or middle"):format(line), 0)
	end
	return if value == "left" then "left" elseif value == "right" then "right" else "middle"
end

local function phase(fields: { [string]: unknown }, line: number): Player.Phase
	local value = fields.phase
	if value ~= "begin" and value ~= "move" and value ~= "end" then
		error(("input log line %d needs a phase of begin, move or end"):format(line), 0)
	end
	return if value == "begin" then "begin" elseif value == "move" then "move" else "end"
end

local function event(fields: { [string]: unknown }, line: number, previous: number, version: number): Event
	local t = number(fields, "t", line)
	if t < previous then
		error(("input log line %d goes back in time"):format(line), 0)
	end
	local kind = fields.kind
	local since = if type(kind) == "string" then SINCE[kind] else nil
	if since ~= nil and since > version then
		error(("input log line %d has kind %s, which needs version %d"):format(line, tostring(kind), since), 0)
	end
	if kind == "key" then
		return { t = t, kind = "key", code = text(fields, "code", line), down = flag(fields, line) }
	elseif kind == "gamepad" then
		return { t = t, kind = "gamepad", button = text(fields, "button", line), down = flag(fields, line) }
	elseif kind == "touch" then
		return {
			t = t,
			kind = "touch",
			x = number(fields, "x", line),
			y = number(fields, "y", line),
			down = flag(fields, line),
		}
	elseif kind == "mark" then
		return { t = t, kind = "mark", name = text(fields, "name", line) }
	elseif kind == "mouse" then
		return {
			t = t,
			kind = "mouse",
			button = button(fields, line),
			x = number(fields, "x", line),
			y = number(fields, "y", line),
			down = flag(fields, line),
		}
	elseif kind == "move" then
		return { t = t, kind = "move", x = number(fields, "x", line), y = number(fields, "y", line) }
	elseif kind == "wheel" then
		local delta = number(fields, "delta", line)
		if delta == 0 then
			error(("input log line %d needs a nonzero delta"):format(line), 0)
		end
		return {
			t = t,
			kind = "wheel",
			x = number(fields, "x", line),
			y = number(fields, "y", line),
			delta = delta,
		}
	elseif kind == "stick" then
		return {
			t = t,
			kind = "stick",
			stick = text(fields, "stick", line),
			x = within(fields, "x", line, -1, 1),
			y = within(fields, "y", line, -1, 1),
		}
	elseif kind == "trigger" then
		return {
			t = t,
			kind = "trigger",
			trigger = text(fields, "trigger", line),
			value = within(fields, "value", line, 0, 1),
		}
	elseif kind == "finger" then
		local id = number(fields, "id", line)
		if id < 0 or id % 1 ~= 0 then
			error(("input log line %d needs a nonnegative whole id"):format(line), 0)
		end
		return {
			t = t,
			kind = "finger",
			id = id,
			x = number(fields, "x", line),
			y = number(fields, "y", line),
			phase = phase(fields, line),
		}
	end
	error(("input log line %d has unknown kind %s"):format(line, tostring(kind)), 0)
end

local function validate(events: { Event }): { Event }
	local checked: { Event } = {}
	local previous = 0
	for index, item in events do
		local entry = event(record(item, index), index, previous, VERSION)
		previous = entry.t
		table.insert(checked, entry)
	end
	return checked
end

local function decode(source: string, decodeJson: (text: string) -> unknown): { Event }
	local events: { Event } = {}
	local previous = 0
	local line = 0
	local headed = false
	local version = VERSION
	local normalized = string.gsub(string.gsub(source, "\r\n", "\n"), "\r", "\n")
	for row in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		line += 1
		if string.match(row, "%S") == nil then
			continue
		end
		local ok, value = pcall(decodeJson, row)
		if not ok then
			error(("input log line %d is not JSON"):format(line), 0)
		end
		local fields = record(value, line)
		if not headed then
			if fields.format ~= FORMAT then
				error("input log must start with a " .. FORMAT .. " header", 0)
			end
			local declared = fields.version
			if type(declared) ~= "number" or declared % 1 ~= 0 or declared < 1 or declared > VERSION then
				error(
					("input log version %s is not supported; this reader reads versions 1 to %d"):format(
						tostring(declared),
						VERSION
					),
					0
				)
			end
			version = declared
			headed = true
			continue
		end
		local entry = event(fields, line, previous, version)
		previous = entry.t
		table.insert(events, entry)
	end
	if not headed then
		error("input log must start with a " .. FORMAT .. " header", 0)
	end
	return events
end

local function encode(events: { Event }, encodeJson: (value: unknown) -> string): string
	local checked = validate(events)
	local version = 1
	for _, entry in checked do
		version = math.max(version, SINCE[entry.kind])
	end
	local lines = { encodeJson { format = FORMAT, version = version } }
	for _, entry in checked do
		table.insert(lines, encodeJson(entry))
	end
	return table.concat(lines, "\n") .. "\n"
end

local function recorder(device: Player.Device, now: () -> number): Recorder
	local events: { Event } = {}
	local startedAt = now()
	local function elapsed(): number
		return math.max(0, now() - startedAt)
	end
	local function push(entry: Event)
		table.insert(events, entry)
	end
	local mouse, move, wheel = device.mouse, device.move, device.wheel
	local stick, trigger, finger = device.stick, device.trigger, device.finger
	return {
		device = {
			key = function(code: string, down: boolean)
				push { t = elapsed(), kind = "key", code = code, down = down }
				device.key(code, down)
			end,
			gamepad = function(button: string, down: boolean)
				push { t = elapsed(), kind = "gamepad", button = button, down = down }
				device.gamepad(button, down)
			end,
			touch = function(x: number, y: number, down: boolean)
				push { t = elapsed(), kind = "touch", x = x, y = y, down = down }
				device.touch(x, y, down)
			end,
			mouse = if mouse == nil
				then nil
				else function(name: Player.Button, x: number, y: number, down: boolean)
					push { t = elapsed(), kind = "mouse", button = name, x = x, y = y, down = down }
					mouse(name, x, y, down)
				end,
			move = if move == nil
				then nil
				else function(x: number, y: number)
					push { t = elapsed(), kind = "move", x = x, y = y }
					move(x, y)
				end,
			wheel = if wheel == nil
				then nil
				else function(x: number, y: number, delta: number)
					push { t = elapsed(), kind = "wheel", x = x, y = y, delta = delta }
					wheel(x, y, delta)
				end,
			stick = if stick == nil
				then nil
				else function(name: string, x: number, y: number)
					push { t = elapsed(), kind = "stick", stick = name, x = x, y = y }
					stick(name, x, y)
				end,
			trigger = if trigger == nil
				then nil
				else function(name: string, value: number)
					push { t = elapsed(), kind = "trigger", trigger = name, value = value }
					trigger(name, value)
				end,
			finger = if finger == nil
				then nil
				else function(id: number, x: number, y: number, state: Player.Phase)
					push { t = elapsed(), kind = "finger", id = id, x = x, y = y, phase = state }
					finger(id, x, y, state)
				end,
		},
		mark = function(name: string)
			assert(name ~= "", "a mark needs a name")
			push { t = elapsed(), kind = "mark", name = name }
		end,
		events = function(): { Event }
			return table.clone(events)
		end,
	}
end

local function capable(events: { Event }, device: Player.Device)
	local present: { [string]: boolean } = {
		key = true,
		gamepad = true,
		touch = true,
		mark = true,
		mouse = device.mouse ~= nil,
		move = device.move ~= nil,
		wheel = device.wheel ~= nil,
		stick = device.stick ~= nil,
		trigger = device.trigger ~= nil,
		finger = device.finger ~= nil,
	}
	for index, entry in events do
		if not present[entry.kind] then
			error(("input log event %d needs a device with %s"):format(index, entry.kind), 0)
		end
	end
end

local function replay(events: { Event }, device: Player.Device, clock: Clock, options: ReplayOptions?): Replay
	local checked = validate(events)
	local speed = if options and options.speed then options.speed else 1
	assert(speed > 0 and speed < math.huge, "replay speed must be positive and finite")
	local onMark = if options then options.onMark else nil
	capable(checked, device)
	local held: { [string]: () -> () } = {}
	local order: { string } = {}
	local result: Replay = { dispatched = 0, marks = {}, released = {}, seconds = 0 }
	local startedAt = clock.now()
	local cursor: Player.Point = { x = 0, y = 0 }

	local function track(id: string, down: boolean, release: () -> ())
		if down then
			if held[id] == nil then
				table.insert(order, id)
			end
			held[id] = release
		elseif held[id] ~= nil then
			held[id] = nil
			table.remove(order, assert(table.find(order, id)))
		end
	end

	local function dispatch(entry: Event)
		local down = entry.down == true
		if entry.kind == "key" then
			local code = assert(entry.code)
			device.key(code, down)
			track("key:" .. code, down, function()
				device.key(code, false)
			end)
		elseif entry.kind == "gamepad" then
			local button = assert(entry.button)
			device.gamepad(button, down)
			track("gamepad:" .. button, down, function()
				device.gamepad(button, false)
			end)
		elseif entry.kind == "touch" then
			local x, y = assert(entry.x), assert(entry.y)
			device.touch(x, y, down)
			track("touch", down, function()
				device.touch(x, y, false)
			end)
		elseif entry.kind == "mouse" then
			local x, y = assert(entry.x), assert(entry.y)
			local name: Player.Button = if entry.button == "left"
				then "left"
				elseif entry.button == "right" then "right"
				else "middle"
			local mouse = assert(device.mouse)
			cursor = { x = x, y = y }
			mouse(name, x, y, down)
			track("mouse:" .. name, down, function()
				mouse(name, cursor.x, cursor.y, false)
			end)
		elseif entry.kind == "move" then
			cursor = { x = assert(entry.x), y = assert(entry.y) }
			assert(device.move)(cursor.x, cursor.y)
		elseif entry.kind == "wheel" then
			assert(device.wheel)(assert(entry.x), assert(entry.y), assert(entry.delta))
		elseif entry.kind == "stick" then
			local name, x, y = assert(entry.stick), assert(entry.x), assert(entry.y)
			local stick = assert(device.stick)
			stick(name, x, y)
			track("stick:" .. name, x ~= 0 or y ~= 0, function()
				stick(name, 0, 0)
			end)
		elseif entry.kind == "trigger" then
			local name, value = assert(entry.trigger), assert(entry.value)
			local trigger = assert(device.trigger)
			trigger(name, value)
			track("trigger:" .. name, value > 0, function()
				trigger(name, 0)
			end)
		elseif entry.kind == "finger" then
			local id, x, y = assert(entry.id), assert(entry.x), assert(entry.y)
			local finger = assert(device.finger)
			finger(id, x, y, assert(entry.phase))
			track("finger:" .. tostring(id), entry.phase ~= "end", function()
				finger(id, x, y, "end")
			end)
		else
			local name = assert(entry.name)
			table.insert(result.marks, name)
			if onMark then
				onMark(name, entry.t)
			end
		end
		result.dispatched += 1
	end

	local ok, failure: unknown = pcall(function()
		for _, entry in checked do
			local due = startedAt + entry.t / speed
			local remaining = due - clock.now()
			if remaining > 0 then
				clock.sleep(remaining)
			end
			dispatch(entry)
		end
	end)
	local problems: { string } = {}
	for index = #order, 1, -1 do
		local id = order[index]
		local released, problem: unknown = pcall(held[id])
		table.insert(result.released, id)
		if not released then
			table.insert(problems, id .. ": " .. tostring(problem))
		end
	end
	result.seconds = clock.now() - startedAt
	if not ok then
		error(
			tostring(failure) .. (if #problems > 0 then "\nrelease failed: " .. table.concat(problems, "; ") else ""),
			0
		)
	end
	if #problems > 0 then
		error("release failed: " .. table.concat(problems, "; "), 0)
	end
	return result
end

return table.freeze {
	FORMAT = FORMAT,
	VERSION = VERSION,
	decode = decode,
	encode = encode,
	validate = validate,
	recorder = recorder,
	replay = replay,
}
