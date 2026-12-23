--!strict

local Player = require "./player"
local Shape = require "../core/shape"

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
local SINCE: { [string]: number } =
	{ key = 1, gamepad = 1, touch = 1, mark = 1, mouse = 2, move = 2, wheel = 2, stick = 2, trigger = 2, finger = 2 }
local BUTTONS: { [string]: Player.Button } = { left = "left", right = "right", middle = "middle" }
local PHASES: { [string]: Player.Phase } = { begin = "begin", move = "move", ["end"] = "end" }

local function record(value: unknown, line: number): { [string]: unknown }
	if type(value) ~= "table" then
		error(("input log line %d is not a JSON object"):format(line), 0)
	end
	return Shape.stringFields(value)
end

local function event(f: { [string]: unknown }, line: number, previous: number, version: number): Event
	local function fail(msg: string): never
		return error(("input log line %d %s"):format(line, msg), 0)
	end
	local function s(k: string): string
		local v = f[k]
		return if type(v) == "string" and v ~= "" then v else fail("needs a non-empty " .. k)
	end
	local function n(k: string): number
		local v = f[k]
		return if type(v) == "number" and v == v and math.abs(v) < math.huge then v else fail("needs a finite " .. k)
	end
	local function b(): boolean
		return if type(f.down) == "boolean" then f.down else fail "needs a boolean down"
	end
	local function w(k: string, lo: number, hi: number): number
		local v = n(k)
		return if v >= lo and v <= hi then v else fail(("needs %s from %d to %d"):format(k, lo, hi))
	end
	local t = n "t"
	if t < previous then
		fail "goes back in time"
	end
	local kind = f.kind
	local since = if type(kind) == "string" then SINCE[kind] else nil
	if since ~= nil and since > version then
		fail(("has kind %s, which needs version %d"):format(tostring(kind), since))
	elseif kind == "key" then
		return { t = t, kind = "key", code = s "code", down = b() }
	elseif kind == "gamepad" then
		return { t = t, kind = "gamepad", button = s "button", down = b() }
	elseif kind == "touch" then
		return { t = t, kind = "touch", x = n "x", y = n "y", down = b() }
	elseif kind == "mark" then
		return { t = t, kind = "mark", name = s "name" }
	elseif kind == "mouse" then
		local btn = if type(f.button) == "string" then BUTTONS[f.button] else nil
		return {
			t = t,
			kind = "mouse",
			button = btn or fail "needs a button of left, right or middle",
			x = n "x",
			y = n "y",
			down = b(),
		}
	elseif kind == "move" then
		return { t = t, kind = "move", x = n "x", y = n "y" }
	elseif kind == "wheel" then
		local d = n "delta"
		return {
			t = t,
			kind = "wheel",
			x = n "x",
			y = n "y",
			delta = if d ~= 0 then d else fail "needs a nonzero delta",
		}
	elseif kind == "stick" then
		return { t = t, kind = "stick", stick = s "stick", x = w("x", -1, 1), y = w("y", -1, 1) }
	elseif kind == "trigger" then
		return { t = t, kind = "trigger", trigger = s "trigger", value = w("value", 0, 1) }
	elseif kind == "finger" then
		local id = n "id"
		if id < 0 or id % 1 ~= 0 then
			fail "needs a nonnegative whole id"
		end
		local p = if type(f.phase) == "string" then PHASES[f.phase] else nil
		return {
			t = t,
			kind = "finger",
			id = id,
			x = n "x",
			y = n "y",
			phase = p or fail "needs a phase of begin, move or end",
		}
	end
	return fail("has unknown kind " .. tostring(kind))
end

local function validate(events: { Event }): { Event }
	local checked: { Event } = {}
	local previous = 0
	for index, item in events do
		local entry = event(record(item, index), index, previous, VERSION)
		previous = entry.t
		checked[index] = entry
	end
	return checked
end

local function decode(source: string, decodeJson: (text: string) -> unknown): { Event }
	local events: { Event } = {}
	local previous, line, headed, version = 0, 0, false, VERSION
	for row in string.gmatch(string.gsub(source, "\r\n?", "\n") .. "\n", "([^\n]*)\n") do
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
			local v = fields.version
			if type(v) ~= "number" or v % 1 ~= 0 or v < 1 or v > VERSION then
				error(
					("input log version %s is not supported; this reader reads versions 1 to %d"):format(
						tostring(v),
						VERSION
					),
					0
				)
			end
			version, headed = v, true
			continue
		end
		local entry = event(fields, line, previous, version)
		previous = entry.t
		events[#events + 1] = entry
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
	for i, entry in checked do
		lines[i + 1] = encodeJson(entry)
	end
	return table.concat(lines, "\n") .. "\n"
end

local function recorder(device: Player.Device, now: () -> number): Recorder
	local events: { Event } = {}
	local startedAt = now()
	local function push(entry: Event)
		events[#events + 1] = entry
	end
	local function t(): number
		return math.max(0, now() - startedAt)
	end
	local mouse, move, wheel = device.mouse, device.move, device.wheel
	local stick, trigger, finger = device.stick, device.trigger, device.finger
	return {
		device = {
			key = function(code: string, down: boolean)
				push { t = t(), kind = "key", code = code, down = down }
				device.key(code, down)
			end,
			gamepad = function(b: string, down: boolean)
				push { t = t(), kind = "gamepad", button = b, down = down }
				device.gamepad(b, down)
			end,
			touch = function(x: number, y: number, down: boolean)
				push { t = t(), kind = "touch", x = x, y = y, down = down }
				device.touch(x, y, down)
			end,
			mouse = mouse and function(b: Player.Button, x: number, y: number, down: boolean)
				push { t = t(), kind = "mouse", button = b, x = x, y = y, down = down }
				mouse(b, x, y, down)
			end,
			move = move and function(x: number, y: number)
				push { t = t(), kind = "move", x = x, y = y }
				move(x, y)
			end,
			wheel = wheel and function(x: number, y: number, d: number)
				push { t = t(), kind = "wheel", x = x, y = y, delta = d }
				wheel(x, y, d)
			end,
			stick = stick and function(name: string, x: number, y: number)
				push { t = t(), kind = "stick", stick = name, x = x, y = y }
				stick(name, x, y)
			end,
			trigger = trigger and function(name: string, v: number)
				push { t = t(), kind = "trigger", trigger = name, value = v }
				trigger(name, v)
			end,
			finger = finger and function(id: number, x: number, y: number, p: Player.Phase)
				push { t = t(), kind = "finger", id = id, x = x, y = y, phase = p }
				finger(id, x, y, p)
			end,
		},
		mark = function(name: string)
			assert(name ~= "", "a mark needs a name")
			push { t = t(), kind = "mark", name = name }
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
	for index, entry in checked do
		if not present[entry.kind] then
			error(("input log event %d needs a device with %s"):format(index, entry.kind), 0)
		end
	end
	local held: { [string]: () -> () } = {}
	local order: { string } = {}
	local result: Replay = { dispatched = 0, marks = {}, released = {}, seconds = 0 }
	local startedAt = clock.now()
	local cursorX = 0
	local cursorY = 0
	local function track(id: string, down: boolean, release: (() -> ())?)
		if down and release ~= nil then
			if held[id] == nil then
				order[#order + 1] = id
			end
			held[id] = release
		elseif not down and held[id] ~= nil then
			held[id] = nil
			table.remove(order, assert(table.find(order, id)))
		end
	end
	local ok, failure: unknown = pcall(function()
		for _, e in checked do
			local rem = startedAt + e.t / speed - clock.now()
			if rem > 0 then
				clock.sleep(rem)
			end
			local k, down = e.kind, e.down == true
			if k == "key" then
				local c = assert(e.code)
				device.key(c, down)
				track(
					"key:" .. c,
					down,
					if down
						then function()
							device.key(c, false)
						end
						else nil
				)
			elseif k == "gamepad" then
				local b = assert(e.button)
				device.gamepad(b, down)
				track(
					"gamepad:" .. b,
					down,
					if down
						then function()
							device.gamepad(b, false)
						end
						else nil
				)
			elseif k == "touch" then
				local x, y = assert(e.x), assert(e.y)
				device.touch(x, y, down)
				track(
					"touch",
					down,
					if down
						then function()
							device.touch(x, y, false)
						end
						else nil
				)
			elseif k == "mouse" then
				local x, y, m, b = assert(e.x), assert(e.y), assert(device.mouse), assert(BUTTONS[assert(e.button)])
				cursorX, cursorY = x, y
				m(b, x, y, down)
				track(
					"mouse:" .. b,
					down,
					if down
						then function()
							m(b, cursorX, cursorY, false)
						end
						else nil
				)
			elseif k == "move" then
				cursorX, cursorY = assert(e.x), assert(e.y)
				assert(device.move)(cursorX, cursorY)
			elseif k == "wheel" then
				assert(device.wheel)(assert(e.x), assert(e.y), assert(e.delta))
			elseif k == "stick" then
				local name, x, y, st = assert(e.stick), assert(e.x), assert(e.y), assert(device.stick)
				st(name, x, y)
				local active = x ~= 0 or y ~= 0
				track(
					"stick:" .. name,
					active,
					if active
						then function()
							st(name, 0, 0)
						end
						else nil
				)
			elseif k == "trigger" then
				local name, v, tr = assert(e.trigger), assert(e.value), assert(device.trigger)
				tr(name, v)
				track(
					"trigger:" .. name,
					v > 0,
					if v > 0
						then function()
							tr(name, 0)
						end
						else nil
				)
			elseif k == "finger" then
				local id, x, y, fn = assert(e.id), assert(e.x), assert(e.y), assert(device.finger)
				fn(id, x, y, assert(e.phase))
				local active = e.phase ~= "end"
				track(
					"finger:" .. tostring(id),
					active,
					if active
						then function()
							fn(id, x, y, "end")
						end
						else nil
				)
			else
				local name = assert(e.name)
				result.marks[#result.marks + 1] = name
				local mark = onMark
				if mark then
					mark(name, e.t)
				end
			end
			result.dispatched += 1
		end
	end)
	local problems: { string } = {}
	for i = #order, 1, -1 do
		local id = order[i]
		local released, problem: unknown = pcall(held[id])
		result.released[#result.released + 1] = id
		if not released then
			problems[#problems + 1] = id .. ": " .. tostring(problem)
		end
	end
	result.seconds = clock.now() - startedAt
	local suffix = if #problems > 0 then "release failed: " .. table.concat(problems, "; ") else nil
	if not ok then
		error(tostring(failure) .. (if suffix then "\n" .. suffix else ""), 0)
	elseif suffix then
		error(suffix, 0)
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
