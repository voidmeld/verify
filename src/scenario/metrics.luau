--!strict

local Metrics = {}

export type Summary = { count: number, mean: number, p90: number, max: number, over: number }
export type Bar = { mean: number?, p90: number?, max: number?, over: number? }
export type Series = { [string]: { number } }

Metrics.PREFIX = "metric|"
Metrics.FIELDS = table.freeze { "count", "mean", "p90", "max", "over" }

function Metrics.reduce(values: { number }, threshold: number?): Summary
	local sorted = table.clone(values)
	table.sort(sorted)
	local count = #sorted
	if count == 0 then
		return { count = 0, mean = 0, p90 = 0, max = 0, over = 0 }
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
	}
end

function Metrics.reduceAll(series: Series, thresholds: { [string]: number }?): { [string]: Summary }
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
	return ("%s%s|%d|%s|%s|%s|%d"):format(
		Metrics.PREFIX,
		name,
		summary.count,
		number(summary.mean),
		number(summary.p90),
		number(summary.max),
		summary.over
	)
end

local function fields(summary: Summary): { number }
	return { summary.count, summary.mean, summary.p90, summary.max, summary.over }
end

function Metrics.judge(name: string, summary: Summary, bar: Bar?): (boolean, string?)
	if bar == nil then
		return true, nil
	end
	local values = fields(summary)
	local limits = { nil, bar.mean, bar.p90, bar.max, bar.over }
	for index, field in Metrics.FIELDS do
		local limit = limits[index]
		if limit ~= nil and values[index] > limit then
			return false, ("%s %s=%s over the bar %s"):format(name, field, number(values[index]), number(limit))
		end
	end
	return true, nil
end

export type Judged = { lines: { string }, ok: boolean, failures: { string } }

local function summaryOf(raw: unknown): Summary?
	if type(raw) ~= "table" then
		return nil
	end
	local row: { [string]: unknown } = {}
	for key, value in raw do
		if type(key) == "string" then
			row[key] = value
		end
	end
	local count, mean, p90, max, over = row.count, row.mean, row.p90, row.max, row.over
	if
		type(count) ~= "number"
		or type(mean) ~= "number"
		or type(p90) ~= "number"
		or type(max) ~= "number"
		or type(over) ~= "number"
		or mean ~= mean
		or p90 ~= p90
		or max ~= max
	then
		return nil
	end
	return { count = count, mean = mean, p90 = p90, max = max, over = over }
end

function Metrics.report(summaries: unknown, bars: { [string]: Bar }?): Judged
	local lines: { string } = {}
	local failures: { string } = {}
	local named: { [string]: Summary } = {}
	local names: { string } = {}
	if type(summaries) == "table" then
		for name, raw in summaries do
			local summary = summaryOf(raw)
			if type(name) == "string" and summary ~= nil then
				named[name] = summary
				table.insert(names, name)
			end
		end
	end
	table.sort(names)
	for _, name in names do
		local summary = named[name]
		table.insert(lines, Metrics.line(name, summary))
		local ok, reason = Metrics.judge(name, summary, if bars ~= nil then bars[name] else nil)
		if not ok and reason ~= nil then
			table.insert(failures, reason)
		end
	end
	for name in bars or {} do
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
	local out =
		{ "| check | metric | count | mean | p90 | max | over |", "| --- | --- | --- | --- | --- | --- | --- |" }
	for _, row in rows do
		for _, line in row.lines do
			local parts = string.split(string.sub(line, #Metrics.PREFIX + 1), "|")
			table.insert(out, ("| %s | %s |"):format(row.check, table.concat(parts, " | ")))
		end
	end
	return if #out > 2 then table.concat(out, "\n") else nil
end

return table.freeze(Metrics)
