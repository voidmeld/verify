--!strict

export type Fields = { [unknown]: unknown }
export type Behavior = {
	name: string,
	label: string,
	quoted: boolean,
	direct: boolean,
	fields: { [string]: unknown },
	meta: { [string]: unknown },
}

local proxyMetatable = getmetatable
local function weak<K, V>(): { [K]: V }
	return setmetatable({}, { __mode = "kvs" })
end

local function setOf(names: string): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for name in string.gmatch(names, "%S+") do
		set[name] = true
	end
	return set
end

local registered = weak<<unknown, string>>()
local registeredMeta = weak<<unknown, string>>()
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

local function kind(value: unknown): string
	local found = behaviorOf(value)
	return if found ~= nil then found.name else registeredOf(value) or typeof(value)
end

local function arithmetic(operation: string, left: unknown, right: unknown): never
	local a, b = kind(left), kind(right)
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
		error(("attempt to compare %s %s %s"):format(kind(left), operator, kind(right)), 2)
	end
end

export type BehaviorOptions = { owner: string?, quoted: boolean?, direct: boolean? }

local function lens<T>(): (unknown) -> T
	local held: unknown
	local view: { T } = setmetatable({}, {
		__index = function(): unknown
			return held
		end,
	})
	return function(value: unknown): T
		held = value
		local out = view[1]
		held = nil
		return out
	end
end

type Reader = (Fields, unknown) -> unknown
local asReader = lens<<Reader>>()
local asFields = lens<<Fields>>()

local function behavior(name: string, options: BehaviorOptions?): Behavior
	local settings: BehaviorOptions = options or {}
	local label = settings.owner or name
	local quoted = settings.quoted == true
	local fieldMeta: { [string]: unknown } = {
		__index = function(_: unknown, key: unknown): unknown
			return invalid(if quoted then "'" .. tostring(key) .. "'" else key, label)
		end,
	}
	local cachedLookup: unknown, cachedReader: Reader? = nil, nil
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
			if lookup == cachedLookup and cachedReader ~= nil then
				return cachedReader(stored, key)
			elseif type(lookup) == "function" then
				local fn = asReader(lookup)
				cachedLookup, cachedReader = lookup, fn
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
			error(("attempt to concatenate %s with %s"):format(kind(left), kind(right)), 2)
		end,
		__len = function(value: unknown): never
			error(("attempt to get length of a %s value"):format(kind(value)), 2)
		end,
		__call = function(value: unknown): never
			error(("attempt to call a %s value"):format(kind(value)), 2)
		end,
	}
	local made: Behavior = {
		name = name,
		label = label,
		quoted = quoted,
		direct = settings.direct == true,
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
		if kind.direct then
			setmetatable(fields, kind.fields)
			mt.__index = fields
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
	return asFields(value)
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
			return asReader(lookup)(stored, key)
		end
	end
	return stored[key]
end

local function of(value: unknown): string?
	local found = behaviorOf(value)
	return if found ~= nil then found.name else nil
end

local function is(value: unknown, expected: Behavior): boolean
	return behaviorOf(value) == expected
end

local function argument(position: number, expected: string, value: unknown): never
	error(("invalid argument #%d (%s expected, got %s)"):format(position, expected, kind(value)), 3)
end

return {
	weak = weak,
	setOf = setOf,
	lens = lens,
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
