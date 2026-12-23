--!strict

export type Fields = { [unknown]: unknown }
export type Behavior = {
	name: string,
	label: string,
	quoted: boolean,
	fields: { [string]: unknown },
	meta: { [string]: unknown },
}

local proxyMetatable = getmetatable
local function weak<K, V>(values: { [K]: V })
	setmetatable(values, { __mode = "kvs" })
end

local registered: { [unknown]: string } = {}
weak(registered)
local registeredMeta: { [unknown]: string } = {}
local kindByMeta: { [unknown]: Behavior } = {}
local fieldStore: { [unknown]: Fields } = setmetatable({}, { __mode = "ks" })

local function behaviorOf(value: unknown): Behavior?
	if type(value) ~= "userdata" and type(value) ~= "table" then
		return nil
	end
	return kindByMeta[proxyMetatable(value)]
end

local function registeredOf(value: unknown): string?
	local direct = registered[value]
	if direct ~= nil then
		return direct
	end
	if type(value) == "userdata" or type(value) == "table" then
		return registeredMeta[proxyMetatable(value)]
	end
	return nil
end

local function invalid(member: unknown, owner: string): never
	error(("%s is not a valid member of %s"):format(tostring(member), owner), 3)
end

local function readOnly(member: unknown, owner: string): never
	error(("%s member of %s is read-only and cannot be assigned to"):format(tostring(member), owner), 3)
end

local function kindOf(value: unknown): string
	local found = behaviorOf(value)
	return if found ~= nil then found.name else registeredOf(value) or typeof(value)
end

local function arithmetic(operation: string, left: unknown, right: unknown): never
	local a, b = kindOf(left), kindOf(right)
	if a == b then
		error(("attempt to perform arithmetic (%s) on %s"):format(operation, a), 3)
	end
	error(("attempt to perform arithmetic (%s) on %s and %s"):format(operation, a, b), 3)
end

local function arithmeticDefault(operation: string): (unknown, unknown) -> never
	return function(left: unknown, right: unknown): never
		return arithmetic(operation, left, right)
	end
end

local function compareDefault(operator: string): (unknown, unknown) -> never
	return function(left: unknown, right: unknown): never
		error(("attempt to compare %s %s %s"):format(kindOf(left), operator, kindOf(right)), 2)
	end
end

export type BehaviorOptions = { owner: string?, quoted: boolean? }

local rawBox: { unknown } = {}
local initSlot: unknown = rawBox
local initMeta: { { typeof(newproxy(false)) } } = setmetatable({}, {
	__index = function(): unknown
		return initSlot
	end,
})
local makeBox = initMeta[1]
initSlot = nil

local function behavior(name: string, options: BehaviorOptions?): Behavior
	local settings: BehaviorOptions = options or {}
	local label = settings.owner or name
	local quoted = settings.quoted == true
	local fieldMeta: { [string]: unknown } = {
		__index = function(_: unknown, key: unknown): unknown
			return invalid(if quoted then "'" .. tostring(key) .. "'" else key, label)
		end,
	}
	local meta: { [string]: unknown } = {
		__index = function(self: unknown, key: unknown): unknown
			local stored = fieldStore[self]
			if type(key) == "string" then
				local direct = stored[key]
				if direct ~= nil then
					return direct
				end
			end
			local lookup = fieldMeta.__index
			if type(lookup) == "function" then
				rawBox[1] = lookup
				local fn: (Fields, unknown) -> unknown = makeBox[1]
				rawBox[1] = nil
				return fn(stored, key)
			end
			return invalid(if quoted then "'" .. tostring(key) .. "'" else key, label)
		end,
		__newindex = function(_: unknown, key: unknown, _value: unknown)
			readOnly(key, label)
		end,
		__add = arithmeticDefault "add",
		__sub = arithmeticDefault "sub",
		__mul = arithmeticDefault "mul",
		__div = arithmeticDefault "div",
		__idiv = arithmeticDefault "idiv",
		__mod = arithmeticDefault "mod",
		__pow = arithmeticDefault "pow",
		__unm = function(value: unknown): never
			return arithmetic("unm", value, value)
		end,
		__lt = compareDefault "<",
		__le = compareDefault "<=",
		__concat = function(left: unknown, right: unknown): never
			error(("attempt to concatenate %s with %s"):format(kindOf(left), kindOf(right)), 2)
		end,
		__len = function(value: unknown): never
			error(("attempt to get length of a %s value"):format(kindOf(value)), 2)
		end,
		__call = function(value: unknown): never
			error(("attempt to call a %s value"):format(kindOf(value)), 2)
		end,
	}
	local made: Behavior = {
		name = name,
		label = label,
		quoted = quoted,
		fields = fieldMeta,
		meta = meta,
	}
	meta.__metatable = made
	kindByMeta[made] = made
	return made
end

local function missing(kind: Behavior, key: unknown): never
	error(
		("%s is not a valid member of %s"):format(
			if kind.quoted then "'" .. tostring(key) .. "'" else tostring(key),
			kind.label
		),
		3
	)
end

local function make(kind: Behavior, fields: Fields)
	local proxy = newproxy(true)
	local mt = proxyMetatable(proxy)
	if type(mt) == "table" then
		for key, handler in kind.meta do
			mt[key] = handler
		end
	end
	fieldStore[proxy] = fields
	return proxy
end

local function fields(value: unknown): Fields
	local stored = fieldStore[value]
	if stored ~= nil then
		return stored
	end
	assert(type(value) == "table")
	rawBox[1] = value
	local out: Fields = makeBox[1]
	rawBox[1] = nil
	return out
end

local function readField(value: unknown, key: unknown): unknown
	local stored = fieldStore[value]
	assert(stored ~= nil)
	if type(key) == "string" then
		local direct = stored[key]
		if direct ~= nil then
			return direct
		end
	end
	local found = behaviorOf(value)
	if found ~= nil then
		local lookup = found.fields.__index
		if type(lookup) == "function" then
			rawBox[1] = lookup
			local fn: (Fields, unknown) -> unknown = makeBox[1]
			rawBox[1] = nil
			return fn(stored, key)
		end
	end
	return stored[key]
end

local function of(value: unknown): string?
	local found = behaviorOf(value)
	return if found ~= nil then found.name else nil
end

local function kind(value: unknown): string
	return kindOf(value)
end

local function is(value: unknown, expected: Behavior): boolean
	return behaviorOf(value) == expected
end

local function argument(position: number, expected: string, value: unknown): never
	error(("invalid argument #%d (%s expected, got %s)"):format(position, expected, kind(value)), 3)
end

return {
	weak = weak,
	registered = registeredOf,
	register = function(value: unknown, name: string)
		registered[value] = name
	end,
	registerMeta = function(meta: unknown, name: string)
		registeredMeta[meta] = name
	end,
	behavior = behavior,
	make = make,
	fields = fields,
	read = readField,
	of = of,
	kind = kind,
	is = is,
	invalid = invalid,
	missing = missing,
	readOnly = readOnly,
	argument = argument,
	arithmetic = arithmetic,
}
