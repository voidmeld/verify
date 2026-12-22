--!strict

local Generator = require "../core/random"
local Types = require "./place-types"
local Vm = require "./value"

local EPOCH = 1700000000

local function derived(source: Generator.Generator): number
	return source.integer(1, 2 ^ 31 - 1)
end

local function install(globals: { [string]: unknown }, engine: Types.Engine, seat: Types.Seat)
	local clock = engine.environment.scheduler.clock
	local generator = Generator.generator(derived(seat.random))
	local function wall(): number
		return EPOCH + clock()
	end
	local function running(): number
		return clock() - seat.startedAt
	end
	local uptime = derived(seat.random) % 100000
	globals.tick = wall
	globals.time = running
	globals.elapsedTime = running
	globals.os = table.freeze {
		clock = function(): number
			return uptime + clock()
		end,
		time = function(value: Vm.Value?): number
			if type(value) == "table" then
				local parts = {
					year = Vm.read(value, "year"),
					month = Vm.read(value, "month"),
					day = Vm.read(value, "day"),
					hour = Vm.read(value, "hour"),
					min = Vm.read(value, "min"),
					sec = Vm.read(value, "sec"),
				}
				local function part(name: string, fallback: number): number
					local item = parts[name]
					return if type(item) == "number" then item else fallback
				end
				return os.time {
					year = part("year", 1970),
					month = part("month", 1),
					day = part("day", 1),
					hour = part("hour", 12),
					min = part("min", 0),
					sec = part("sec", 0),
				}
			end
			return math.floor(wall())
		end,
		date = function(format: string?, at: number?): unknown
			return os.date(format or "%c", at or math.floor(wall()))
		end,
		difftime = os.difftime,
	}
	local mathematics: { [string]: unknown } = {}
	local native = Vm.value(math)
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
