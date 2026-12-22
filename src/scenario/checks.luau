--!strict

local Metrics = require "./metrics"
local Shape = require "../core/shape"

export type Limits = { [string]: Metrics.Bar }
export type Row = { name: string, ok: boolean, detail: string }
export type Reported = { read name: string, read ok: boolean, read detail: string? }
export type Declaration = { read limits: { [string]: Limits }?, read reported: { string }? }
export type Declared = {
	read names: { string },
	read limits: { [string]: Limits },
	read reported: { [string]: boolean },
}
export type Verdict = { ok: boolean, rows: { Row }, unreported: { string }, failures: { string } }

local UNREPORTED = "nothing reported this check"
local FIELDS: { [string]: boolean } = { mean = true, p90 = true, max = true, over = true, min = true, count = true }

local function barOf(label: string, raw: unknown): Metrics.Bar
	local fields = Shape.record(raw, label)
	for field, limit in fields do
		assert(FIELDS[field], ("%s has an unknown limit %s"):format(label, field))
		assert(Shape.finite(limit), ("%s %s must be a finite number"):format(label, field))
	end
	local function limit(field: string): number?
		local value = fields[field]
		return if type(value) == "number" then value else nil
	end
	local bar: Metrics.Bar = {
		mean = limit "mean",
		p90 = limit "p90",
		max = limit "max",
		over = limit "over",
		min = limit "min",
		count = limit "count",
	}
	assert(bar.count == nil or Shape.nonnegativeInteger(bar.count), label .. " count must be a whole number")
	assert(bar.min == nil or bar.max == nil or bar.min <= bar.max, label .. " has a min above its max")
	return table.freeze(bar)
end

local function define(declaration: Declaration): Declared
	local limits: { [string]: Limits } = {}
	local reported: { [string]: boolean } = {}
	local seen: { [string]: boolean } = {}
	for name, bars in declaration.limits or {} do
		assert(type(name) == "string" and name ~= "", "a check needs a name")
		local copied: Limits = {}
		for metric, bar in bars do
			assert(type(metric) == "string" and metric ~= "", "check " .. name .. " has a limit without a metric")
			copied[metric] = barOf(("check %s %s"):format(name, metric), bar)
		end
		assert(
			next(copied) ~= nil,
			("check %s has no limits; list it in reported when host code judges it"):format(name)
		)
		limits[name], seen[name] = table.freeze(copied), true
	end
	for _, name in declaration.reported or {} do
		assert(name ~= "", "a check needs a name")
		assert(not reported[name], "check " .. name .. " is reported twice in the declaration")
		reported[name], seen[name] = true, true
	end
	local names = Shape.sortedKeys(seen)
	assert(#names > 0, "a declaration needs at least one check")
	return table.freeze {
		names = table.freeze(names),
		limits = table.freeze(limits),
		reported = table.freeze(reported),
	}
end

local function judge(declared: Declared, measurements: unknown, rows: { read [number]: Reported }?): Verdict
	local readings = Metrics.readings(measurements)
	local given: { [string]: { Reported } } = {}
	for _, row in rows or {} do
		local list = given[row.name] or {}
		given[row.name] = list
		table.insert(list, row)
	end
	local verdict: Verdict = { ok = true, rows = {}, unreported = {}, failures = {} }
	local function conclude(name: string, faults: { string }, note: string)
		local ok = #faults == 0
		table.insert(verdict.rows, { name = name, ok = ok, detail = if ok then note else table.concat(faults, "; ") })
		if not ok then
			verdict.ok = false
			table.insert(verdict.failures, name .. ": " .. table.concat(faults, "; "))
		end
	end
	for _, name in declared.names do
		local faults: { string } = {}
		local answered = 0
		local note = ""
		local bars = declared.limits[name]
		for _, metric in Shape.sortedKeys(bars or {}) do
			local reading = readings[metric]
			if reading == nil then
				table.insert(faults, metric .. " was not measured")
				continue
			end
			answered += 1
			local ok, reason = Metrics.judge(metric, reading, bars[metric])
			if not ok then
				table.insert(faults, reason or metric .. " failed")
			end
		end
		if declared.reported[name] then
			local list = given[name] or {}
			answered += #list
			if #list == 0 then
				table.insert(faults, UNREPORTED)
			elseif #list > 1 then
				table.insert(faults, ("reported %d times"):format(#list))
			end
			for _, row in list do
				if row.ok ~= true then
					table.insert(faults, row.detail or "failed without a detail")
				else
					note = row.detail or note
				end
			end
		end
		if answered == 0 then
			table.insert(verdict.unreported, name)
			if not declared.reported[name] then
				table.insert(faults, 1, UNREPORTED)
			end
		end
		conclude(name, faults, note)
	end
	for _, name in Shape.sortedKeys(given) do
		if not declared.reported[name] then
			local faults = { "a row was reported for a check that does not declare one" }
			for _, row in given[name] do
				if row.ok ~= true then
					table.insert(faults, row.detail or "failed without a detail")
				end
			end
			conclude(name, faults, "")
		end
	end
	table.sort(verdict.failures)
	table.sort(verdict.rows, function(a: Row, b: Row): boolean
		return a.name < b.name
	end)
	return verdict
end

return table.freeze { define = define, judge = judge }
