--!strict

local Environment = require "./environment"
local Names = require "./datatypes/names"
local Vm = require "./value"

type Instance = Environment.Instance
export type Packed = { items: { unknown }, count: number, least: number, most: number }
export type Resolve = (Instance) -> Instance?

local UNRELIABLE_LIMIT = 1000
local TRANSFERABLE: { [string]: number } = {
	Axes = 4,
	BrickColor = 8,
	CFrame = 52,
	Color3 = 16,
	ColorSequence = 400,
	Content = 200,
	DateTime = 12,
	Enum = 12,
	EnumItem = 12,
	Enums = 4,
	Faces = 4,
	Font = 200,
	NumberRange = 12,
	NumberSequence = 260,
	NumberSequenceKeypoint = 16,
	ColorSequenceKeypoint = 24,
	PhysicalProperties = 28,
	Ray = 28,
	Rect = 20,
	Region3 = 28,
	TweenInfo = 40,
	UDim = 12,
	UDim2 = 20,
	Vector2 = 12,
	Vector2int16 = 8,
	Vector3 = 16,
	Vector3int16 = 12,
}

local references: { [unknown]: Instance } = {}
setmetatable(references, { __mode = "ks" })

local function unsupported(message: string): never
	error("unsupported_remote_argument: " .. message, 0)
end

local KEY_NAMES: { [string]: string } = {
	BrickColor = "int",
	CFrame = "CoordinateFrame",
	Color3 = "Color3",
	EnumItem = "token",
	Font = "Font",
	NumberRange = "NumberRange",
	Ray = "Ray",
	Rect = "Rect2D",
	UDim = "UDim",
	UDim2 = "UDim2",
	Vector2 = "Vector2",
	Vector2int16 = "Vector2int16",
	Vector3 = "Vector3",
	Vector3int16 = "Vector3int16",
}

local function keyText(key: unknown): string
	if Environment.isInstance(key) then
		return ("<Instance> (%s)"):format(tostring(Environment.assertInstance(key).Name))
	end
	local kind = Names.kind(key)
	if kind == "boolean" or kind == "thread" then
		error("Invalid table key type used", 0)
	end
	local name = KEY_NAMES[kind]
	if name == nil then
		unsupported(("a %s as a table key has no modelled text"):format(kind))
	end
	return ("<%s> (%s)"):format(name, tostring(key))
end

local function pack(...: unknown): Packed
	local packed: Packed = { items = {}, count = select("#", ...), least = 0, most = 0 }
	local path: { [unknown]: boolean } = {}
	local function charge(least: number, most: number)
		packed.least += least
		packed.most += most
	end
	local function copy(value: unknown): unknown
		if value == nil or type(value) == "function" then
			charge(0, 1)
			return nil
		end
		if Environment.isInstance(value) then
			local reference = table.freeze {}
			references[reference] = Environment.assertInstance(value)
			charge(1, 20)
			return reference
		end
		local kind = Names.kind(value)
		if kind == "string" then
			assert(type(value) == "string")
			charge(#value, #value + 6)
			return value
		elseif kind == "number" then
			charge(1, 9)
			return value
		elseif kind == "boolean" then
			charge(1, 2)
			return value
		elseif kind == "buffer" then
			assert(type(value) == "buffer")
			local size = buffer.len(value)
			local copied = buffer.create(size)
			buffer.copy(copied, 0, value, 0, size)
			charge(size, size + 6)
			return copied
		elseif kind == "table" then
			local source = Vm.value(value)
			assert(type(source) == "table")
			if path[value] then
				error("tables cannot be cyclic", 0)
			end
			path[value] = true
			charge(1, 6)
			local result: { [unknown]: unknown } = {}
			local length, total, named = rawlen(source), 0, false
			for key in next, source do
				total += 1
				if type(key) ~= "number" then
					named = true
				end
			end
			if named then
				for key, item in next, source do
					if type(key) == "number" then
						unsupported "a table with both numeric and named keys; send an array or a dictionary"
					end
					local text = if type(key) == "string" then key else keyText(key)
					if result[text] ~= nil then
						unsupported(("two table keys become the same text %q"):format(text))
					end
					charge(#text, #text + 5)
					result[text] = copy(item)
				end
			else
				if total ~= length then
					unsupported "a numeric table with gaps; send an array without nil, or a dictionary with string keys"
				end
				for index = 1, length do
					local item = copy(source[index])
					if item == nil then
						unsupported "a function inside an array leaves a gap; send an array without functions"
					end
					result[index] = item
				end
			end
			path[value] = nil
			return result
		end
		local size = TRANSFERABLE[kind]
		if size == nil then
			unsupported(("a %s cannot cross a remote"):format(kind))
		end
		if kind == "Content" and Names.fields(value).Object ~= nil then
			unsupported "Content backed by an object"
		end
		charge(1, size)
		return value
	end
	for index = 1, packed.count do
		packed.items[index] = copy((select(index, ...)))
	end
	return packed
end

local function unpack(packed: Packed, resolve: Resolve): ...unknown
	local function copy(value: unknown): unknown
		local reference = references[value]
		if reference ~= nil then
			return resolve(reference)
		end
		if type(value) == "buffer" then
			local size = buffer.len(value)
			local copied = buffer.create(size)
			buffer.copy(copied, 0, value, 0, size)
			return copied
		end
		local source = Vm.value(value)
		if type(source) == "table" then
			local result: { [unknown]: unknown } = {}
			local length = rawlen(source)
			for key, item in next, source do
				local copied = copy(item)
				if copied == nil and type(key) == "number" and key < length then
					unsupported "an array holds an instance that the receiver does not have, which leaves a gap"
				end
				result[key] = copied
			end
			return result
		end
		return value
	end
	local results: { [number]: unknown } = {}
	for index = 1, packed.count do
		results[index] = copy(packed.items[index])
	end
	return table.unpack(results, 1, packed.count)
end

local function deliverable(packed: Packed): boolean
	if packed.least > UNRELIABLE_LIMIT then
		return false
	end
	if packed.most > UNRELIABLE_LIMIT then
		unsupported(
			("an unreliable payload of between %d and %d bytes; the engine drops payloads above %d bytes and the exact size is not modelled"):format(
				packed.least,
				packed.most,
				UNRELIABLE_LIMIT
			)
		)
	end
	return true
end

return { pack = pack, unpack = unpack, deliverable = deliverable, UNRELIABLE_LIMIT = UNRELIABLE_LIMIT }
