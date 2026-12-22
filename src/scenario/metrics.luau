--!strict

local Shape = require "../core/shape"
local Values = require "./metric-values"

local Metrics = {}

export type Summary = Values.Summary
export type Limit = Values.Limit
export type Series = { read [string]: { read [number]: number } }

Metrics.PREFIX = "metric|"
Metrics.FIELDS = table.freeze { "count", "mean", "p90", "max", "over", "min" }

function Metrics.reduce(values: { read [number]: number }, threshold: number?): Summary
	assert(threshold == nil or Shape.finite(threshold), "a metric threshold must be a finite number")
	local sorted: { number } = {}
	for _, value in values do
		table.insert(sorted, value)
	end
	table.sort(sorted)
	local count = #sorted
	if count == 0 then
		return { count = 0, mean = 0, p90 = 0, max = 0, over = 0, min = 0, threshold = threshold }
	end
	local sum, over = 0, 0
	for _, value in sorted do
		sum += value
		if threshold ~= nil and value > threshold then
			over += 1
		end
	end
	return {
		count = count,
		mean = sum / count,
		p90 = sorted[math.ceil(count * 0.9)],
		max = sorted[count],
		over = over,
		min = sorted[1],
		threshold = threshold,
	}
end

function Metrics.reduceAll(series: Series, thresholds: { read [string]: number }?): { [string]: Summary }
	local out: { [string]: Summary } = {}
	for name, values in series do
		out[name] = Metrics.reduce(values, if thresholds ~= nil then thresholds[name] else nil)
	end
	return out
end

local function number(value: number): string
	return (string.gsub(string.gsub(("%.3f"):format(value), "0+$", ""), "%.$", ""))
end

function Metrics.line(name: string, summary: Summary): string
	local line = ("%s%s|%d|%s|%s|%s|%d"):format(
		Metrics.PREFIX,
		name,
		summary.count,
		number(summary.mean),
		number(summary.p90),
		number(summary.max),
		summary.over
	)
	local lowest = summary.min
	return if lowest ~= nil then line .. "|" .. number(lowest) else line
end

function Metrics.judge(name: string, summary: Summary, limit: Limit?): (boolean, string?)
	if limit == nil then
		return true, nil
	end
	return Values.judge(name, summary, Values.limitOf("metric " .. name, limit))
end

export type Judged = { lines: { string }, ok: boolean, failures: { string } }

function Metrics.decode(summaries: unknown): { [string]: Summary }
	assert(type(summaries) == "table", "metric summaries must be a table")
	local found, malformed = Values.summaries(summaries)
	if #malformed > 0 then
		error(table.concat(malformed, ", ") .. " is not a metric summary", 0)
	end
	return found
end

function Metrics.report(summaries: unknown, limits: { read [string]: Limit }?): Judged
	local lines: { string } = {}
	local failures: { string } = {}
	local checked: { [string]: Limit } = {}
	for name, limit in limits or {} do
		checked[name] = Values.limitOf("metric " .. name, limit)
	end
	local named = Values.summaries(summaries)
	for _, name in Shape.sortedKeys(named) do
		local summary, limit = named[name], checked[name]
		table.insert(lines, Metrics.line(name, summary))
		if limit ~= nil then
			local ok, reason = Values.judge(name, summary, limit)
			if not ok and reason ~= nil then
				table.insert(failures, reason)
			end
		end
	end
	for name in checked do
		if named[name] == nil then
			table.insert(failures, name .. " was not measured")
		end
	end
	table.sort(failures)
	return { lines = lines, ok = #failures == 0, failures = failures }
end

function Metrics.extract(detail: unknown): { string }
	local lines: { string } = {}
	if type(detail) ~= "string" then
		return lines
	end
	for line in string.gmatch(detail, "[^\n]+") do
		if string.sub(line, 1, #Metrics.PREFIX) == Metrics.PREFIX then
			table.insert(lines, line)
		end
	end
	return lines
end

function Metrics.format(rows: { { check: string, lines: { string } } }): string?
	local out = {
		"| check | metric | count | mean | p90 | max | over | min |",
		"| --- | --- | --- | --- | --- | --- | --- | --- |",
	}
	for _, row in rows do
		for _, line in row.lines do
			local parts = string.split(string.sub(line, #Metrics.PREFIX + 1), "|")
			while #parts <= #Metrics.FIELDS do
				table.insert(parts, "")
			end
			table.insert(out, ("| %s | %s |"):format(row.check, table.concat(parts, " | ")))
		end
	end
	return if #out > 2 then table.concat(out, "\n") else nil
end

return table.freeze(Metrics)
