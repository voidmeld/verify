--!strict

local Verify = require "../core"
local Wire = require "./wire"

type PlanBatch = Verify.PlanBatch
type PlanUnit = Verify.PlanUnit

local WIRE_VERSION = 1

local function encode(batch: PlanBatch): string
	return Wire.encode {
		wireVersion = WIRE_VERSION,
		id = batch.id,
		index = batch.index,
		deadlineSeconds = batch.deadlineSeconds,
		units = batch.units,
	}
end

local function reqStr(v: unknown, label: string): string
	if type(v) ~= "string" or v == "" then
		error(("batch wire %s must be a non-empty string"):format(label), 3)
	end
	return v
end
local function optStr(v: unknown, label: string): string?
	if v ~= nil and type(v) ~= "string" then
		error(("batch wire %s must be a string"):format(label), 3)
	end
	return v
end
local function optNum(v: unknown, label: string): number?
	if v ~= nil and type(v) ~= "number" then
		error(("batch wire %s must be a number"):format(label), 3)
	end
	return v
end
local function strings(v: unknown): { string }
	if v == nil then
		return {}
	end
	if type(v) ~= "table" then
		error("batch wire string list must be an array", 3)
	end
	local result: { string } = {}
	for _, item in v do
		if type(item) == "string" then
			result[#result + 1] = item
		end
	end
	return result
end

local function decode(encoded: string): PlanBatch
	local parsed, value = pcall(Wire.parse, encoded)
	if not parsed then
		error("unparseable batch: " .. tostring(value), 2)
	end
	if type(value) ~= "table" then
		error("a batch must decode to a table", 2)
	end
	local raw = Wire.record(value)
	if raw.wireVersion ~= WIRE_VERSION then
		error(("unsupported batch wire version %s; expected %d"):format(tostring(raw.wireVersion), WIRE_VERSION), 2)
	end
	if type(raw.index) ~= "number" then
		error("batch wire index must be a number", 2)
	end
	assert(type(raw.units) == "table", "batch wire units must be an array")
	local units: { PlanUnit } = {}
	for _, rawUnit in raw.units do
		assert(type(rawUnit) == "table", "batch unit must be a table")
		local item = Wire.record(rawUnit)
		units[#units + 1] = {
			id = reqStr(item.id, "unit id"),
			locator = reqStr(item.locator, "unit locator"),
			group = optStr(item.group, "unit group"),
			tags = strings(item.tags),
			requires = strings(item.requires),
			deadlineSeconds = optNum(item.deadlineSeconds, "unit deadlineSeconds"),
			weight = if type(item.weight) == "number" then item.weight else 1,
		}
	end
	return {
		id = reqStr(raw.id, "id"),
		index = raw.index,
		units = units,
		deadlineSeconds = optNum(raw.deadlineSeconds, "deadlineSeconds"),
	}
end

return { encode = encode, decode = decode }
