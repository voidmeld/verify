--!strict

local Shape = require "../core/shape"
local Values = require "./metric-values"

export type Summary = Values.Summary
export type Limit = Values.Limit
export type Series = { read [string]: { read [number]: number } }
export type Judged = { lines: { string }, ok: boolean, failures: { string } }

local Metrics = {
	PREFIX = "metric|",
	FIELDS = table.freeze { "count", "mean", "p90", "max", "over", "min" },
}

function Metrics.reduce(values: { read [number]: number }, threshold: number?): Summary
	assert(threshold == nil or Shape.finite(threshold), "a metric threshold must be a finite number")
	local sorted: { number } = {}
	local count, sum, over = 0, 0, 0
	for _, value in values do
		count += 1
		sorted[count] = value
		sum += value
		if threshold ~= nil and value > threshold then
			over += 1
		end
	end
	if count == 0 then
		return { count = 0, mean = 0, p90 = 0, max = 0, over = 0, min = 0, threshold = threshold }
	end
	table.sort(sorted)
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

local function num(value: number): string
	return (string.gsub(string.gsub(("%.3f"):format(value), "0+$", ""), "%.$", ""))
end

function Metrics.line(name: string, summary: Summary): string
	local line = ("%s%s|%d|%s|%s|%s|%d"):format(
		Metrics.PREFIX,
		name,
		summary.count,
		num(summary.mean),
		num(summary.p90),
		num(summary.max),
		summary.over
	)
	return if summary.min ~= nil then line .. "|" .. num(summary.min) else line
end

function Metrics.judge(name: string, summary: Summary, limit: Limit?): (boolean, string?)
	if limit == nil then
		return true, nil
	end
	return Values.judge(name, summary, Values.limitOf("metric " .. name, limit))
end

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
		lines[#lines + 1] = Metrics.line(name, summary)
		if limit ~= nil then
			local ok, reason = Values.judge(name, summary, limit)
			if not ok and reason ~= nil then
				failures[#failures + 1] = reason
			end
		end
	end
	for name in checked do
		if named[name] == nil then
			failures[#failures + 1] = name .. " was not measured"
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
			lines[#lines + 1] = line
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
				parts[#parts + 1] = ""
			end
			out[#out + 1] = ("| %s | %s |"):format(row.check, table.concat(parts, " | "))
		end
	end
	return if #out > 2 then table.concat(out, "\n") else nil
end

return table.freeze(Metrics)
