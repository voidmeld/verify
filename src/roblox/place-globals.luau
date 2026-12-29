--!strict
local DateTime = require "./datatypes/datetime"
local Scheduler = require "./scheduler"
local SeatGlobals = require "./seat-globals"
local Types = require "./place-types"
local Utf8Library = require "./utf8-library"

type Instance = Types.Instance

local BUILTINS: { [string]: unknown } = {
	_VERSION = _VERSION,
	assert = assert,
	bit32 = bit32,
	buffer = buffer,
	error = error,
	getmetatable = getmetatable,
	ipairs = ipairs,
	math = math,
	newproxy = newproxy,
	next = next,
	pairs = pairs,
	pcall = pcall,
	rawequal = rawequal,
	rawget = rawget,
	rawlen = rawlen,
	rawset = rawset,
	select = select,
	setmetatable = setmetatable,
	string = string,
	table = table,
	tonumber = tonumber,
	tostring = tostring,
	unpack = table.unpack,
	xpcall = xpcall,
}
table.freeze(BUILTINS)

local function install(
	globals: { [string]: unknown },
	engine: Types.Engine,
	requireInstance: (unknown) -> unknown,
	seat: Types.Seat?
)
	local scheduler = engine.environment.scheduler
	local clock = scheduler.clock
	local function wall(): number
		return SeatGlobals.EPOCH + clock()
	end
	local function logger(kind: string): (...unknown) -> ()
		return function(...: unknown)
			local parts: { string } = {}
			for index = 1, select("#", ...) do
				parts[#parts + 1] = tostring((select(index, ...)))
			end
			engine.record(kind, table.concat(parts, " "), engine.currentSource())
			local stopped = scheduler.halted()
			if stopped then
				error(stopped, 0)
			end
		end
	end
	globals.game = engine.game
	globals.workspace = engine.service "Workspace"
	globals.Workspace = globals.workspace
	globals.require = requireInstance
	globals.Instance = {
		new = function(className: string, parent: Instance?): unknown
			local object = engine.newInstance(className)
			if parent ~= nil then
				object.Parent = parent
			end
			return object
		end,
		fromExisting = function(template: Instance): unknown
			return template:Clone()
		end,
	}
	local datatypeGlobals: unknown = engine.datatypes
	assert(type(datatypeGlobals) == "table", "expected datatype globals")
	for name, value in datatypeGlobals do
		assert(type(name) == "string", "expected datatype global name")
		globals[name] = value
	end
	for name, value in BUILTINS do
		globals[name] = value
	end
	globals.typeof = engine.typeName
	globals.type = function(value: unknown): string
		local kind = type(value)
		return if kind == "table" and engine.typeName(value) ~= "table" then "userdata" else kind
	end
	globals.print = logger "print"
	globals.warn = logger "warn"
	globals.task = {
		wait = scheduler.wait,
		spawn = scheduler.spawn,
		defer = scheduler.defer,
		delay = scheduler.delay,
		cancel = scheduler.cancel,
		synchronize = function() end,
		desynchronize = function() end,
	}
	globals.wait = scheduler.wait
	globals.spawn = scheduler.spawn
	globals.delay = function(seconds: number, callback: Scheduler.Task)
		return scheduler.delay(seconds, callback)
	end
	globals.tick = clock
	globals.time = clock
	globals.elapsedTime = clock
	globals.DateTime = table.freeze(DateTime.constructor(wall))
	globals.os = {
		clock = clock,
		time = function(): number
			return math.floor(wall())
		end,
		date = os.date,
		difftime = os.difftime,
	}
	globals.coroutine = scheduler.coroutines
	globals.utf8 = Utf8Library.create()
	globals.debug = table.freeze {
		info = debug.info,
		traceback = debug.traceback,
		profilebegin = function(label: string)
			assert(type(label) == "string", "profile label must be a string")
		end,
		profileend = function() end,
		setmemorycategory = function(category: string)
			assert(type(category) == "string", "memory category must be a string")
		end,
	}
	globals.shared = {}
	globals._G = {}
	if seat then
		SeatGlobals.install(globals, engine, seat)
	end
end

return install
