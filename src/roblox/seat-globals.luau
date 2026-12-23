--!strict
local Generator = require "../core/random"
local Types = require "./place-types"
local Vm = require "./value"

local EPOCH = 1700000000
local function derived(source: Generator.Generator): number
	return source.integer(1, 2 ^ 31 - 1)
end
local function timePart(value: Vm.Value, name: string, fallback: number): number
	local item = Vm.read(value, name)
	return if type(item) == "number" then item else fallback
end

local function install(globals: { [string]: unknown }, engine: Types.Engine, seat: Types.Seat)
	local clock, generator = engine.environment.scheduler.clock, Generator.generator(derived(seat.random))
	local uptime = derived(seat.random) % 100000
	local function wall(): number
		return EPOCH + clock()
	end
	local function running(): number
		return clock() - seat.startedAt
	end
	globals.tick, globals.time, globals.elapsedTime = wall, running, running
	globals.os = table.freeze {
		clock = function(): number
			return uptime + clock()
		end,
		time = function(value: Vm.Value?): number
			if type(value) == "table" then
				return os.time {
					year = timePart(value, "year", 1970),
					month = timePart(value, "month", 1),
					day = timePart(value, "day", 1),
					hour = timePart(value, "hour", 12),
					min = timePart(value, "min", 0),
					sec = timePart(value, "sec", 0),
				}
			end
			return math.floor(wall())
		end,
		date = function(format: string?, at: number?): unknown
			return os.date(format or "%c", at or math.floor(wall()))
		end,
		difftime = os.difftime,
	}
	local mathematics: { [string]: unknown }, native = {}, Vm.value(math)
	assert(type(native) == "table")
	for name, value in native do
		assert(type(name) == "string")
		mathematics[name] = value
	end
	mathematics.random = function(first: number?, second: number?): number
		if first == nil then
			return generator.next()
		end
		local low, high = if second == nil then 1 else first, second or first
		assert(high >= low, "invalid argument #2 to 'random' (interval is empty)")
		return generator.integer(low, high)
	end
	mathematics.randomseed = function(seed: number)
		generator = Generator.generator(seed)
	end
	globals.math = table.freeze(mathematics)
	globals.Random = table.freeze {
		new = function(seed: number?): unknown
			return engine.datatypes.Random.new(seed or derived(generator))
		end,
	}
end

return { install = install, EPOCH = EPOCH }
