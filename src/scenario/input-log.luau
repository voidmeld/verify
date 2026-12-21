--!strict

local Player = require "./player"

export type Event = {
	read t: number,
	read kind: "key" | "gamepad" | "touch" | "mark",
	read code: string?,
	read button: string?,
	read x: number?,
	read y: number?,
	read down: boolean?,
	read name: string?,
}
export type Clock = Player.Clock
export type ReplayOptions = { read speed: number?, read onMark: ((name: string, t: number) -> ())? }
export type Replay = { dispatched: number, marks: { string }, released: { string }, seconds: number }
export type Recorder = { device: Player.Device, mark: (name: string) -> (), events: () -> { Event } }

local FORMAT = "verify-input-log"
local VERSION = 1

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

local function event(fields: { [string]: unknown }, line: number, previous: number): Event
	local t = number(fields, "t", line)
	if t < previous then
		error(("input log line %d goes back in time"):format(line), 0)
	end
	local kind = fields.kind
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
	end
	error(("input log line %d has unknown kind %s"):format(line, tostring(kind)), 0)
end

local function validate(events: { Event }): { Event }
	local checked: { Event } = {}
	local previous = 0
	for index, item in events do
		local entry = event(record(item, index), index, previous)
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
			if fields.version ~= VERSION then
				error(
					("input log version %s is not supported; this reader reads version %d"):format(
						tostring(fields.version),
						VERSION
					),
					0
				)
			end
			headed = true
			continue
		end
		local entry = event(fields, line, previous)
		previous = entry.t
		table.insert(events, entry)
	end
	if not headed then
		error("input log must start with a " .. FORMAT .. " header", 0)
	end
	return events
end

local function encode(events: { Event }, encodeJson: (value: unknown) -> string): string
	local lines = { encodeJson { format = FORMAT, version = VERSION } }
	for _, entry in validate(events) do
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

local function replay(events: { Event }, device: Player.Device, clock: Clock, options: ReplayOptions?): Replay
	local checked = validate(events)
	local speed = if options and options.speed then options.speed else 1
	assert(speed > 0 and speed < math.huge, "replay speed must be positive and finite")
	local onMark = if options then options.onMark else nil
	local held: { [string]: () -> () } = {}
	local order: { string } = {}
	local result: Replay = { dispatched = 0, marks = {}, released = {}, seconds = 0 }
	local startedAt = clock.now()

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
