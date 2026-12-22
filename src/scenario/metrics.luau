--!strict

local Metrics = {}

export type Summary = { count: number, mean: number, p90: number, max: number, over: number, min: number }
export type Reading = {
	read count: number,
	read mean: number,
	read p90: number,
	read max: number,
	read over: number,
	read min: number?,
}
export type Bar = { mean: number?, p90: number?, max: number?, over: number?, min: number?, count: number? }
export type Series = { [string]: { number } }

Metrics.PREFIX = "metric|"
Metrics.FIELDS = table.freeze { "count", "mean", "p90", "max", "over", "min" }

function Metrics.reduce(values: { number }, threshold: number?): Summary
	local sorted = table.clone(values)
	table.sort(sorted)
	local count = #sorted
	if count == 0 then
		return { count = 0, mean = 0, p90 = 0, max = 0, over = 0, min = 0 }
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

function Metrics.line(name: string, summary: Reading): string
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

local function shown(value: number): string
	return ("%.10g"):format(value)
end

function Metrics.judge(name: string, summary: Reading, bar: Bar?): (boolean, string?)
	if bar == nil then
		return true, nil
	end
	local required = bar.count or 1
	if not (summary.count >= required) then
		return false, ("%s has %s of %s required samples"):format(name, shown(summary.count), shown(required))
	end
	if summary.count == 0 then
		return true, nil
	end
	if summary.mean ~= summary.mean then
		return false, name .. " has a sample that is not a number"
	end
	local broken: { string } = {}
	local function under(field: string, value: number, limit: number?)
		if limit ~= nil and not (value <= limit) then
			table.insert(broken, ("%s %s=%s over the bar %s"):format(name, field, shown(value), shown(limit)))
		end
	end
	under("mean", summary.mean, bar.mean)
	under("p90", summary.p90, bar.p90)
	under("max", summary.max, bar.max)
	under("over", summary.over, bar.over)
	local floor, lowest = bar.min, summary.min
	if floor ~= nil then
		if lowest == nil then
			table.insert(broken, name .. " was published without its minimum")
		elseif not (lowest >= floor) then
			table.insert(broken, ("%s min=%s under the bar %s"):format(name, shown(lowest), shown(floor)))
		end
	end
	if #broken > 0 then
		return false, table.concat(broken, "; ")
	end
	return true, nil
end

export type Judged = { lines: { string }, ok: boolean, failures: { string } }

local function readingOf(raw: unknown): Reading?
	if type(raw) ~= "table" then
		return nil
	end
	local row: { [string]: unknown } = {}
	for key, value in raw do
		if type(key) == "string" then
			row[key] = value
		end
	end
	local count, mean, p90, max, over, min = row.count, row.mean, row.p90, row.max, row.over, row.min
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
	return {
		count = count,
		mean = mean,
		p90 = p90,
		max = max,
		over = over,
		min = if type(min) == "number" and min == min then min else nil,
	}
end

function Metrics.readings(summaries: unknown): { [string]: Reading }
	local out: { [string]: Reading } = {}
	if type(summaries) == "table" then
		for name, raw in summaries do
			local reading = readingOf(raw)
			if type(name) == "string" and reading ~= nil then
				out[name] = reading
			end
		end
	end
	return out
end

function Metrics.decode(summaries: unknown, prefix: string?): { [string]: Summary }
	assert(type(summaries) == "table", "metric summaries must be a table")
	local out: { [string]: Summary } = {}
	for name, raw in summaries do
		assert(type(name) == "string", "a metric summary needs a name")
		local reading = readingOf(raw)
		if reading == nil or reading.min == nil then
			error(name .. " is not a metric summary", 0)
		end
		out[(prefix or "") .. name] = {
			count = reading.count,
			mean = reading.mean,
			p90 = reading.p90,
			max = reading.max,
			over = reading.over,
			min = reading.min,
		}
	end
	return out
end

function Metrics.report(summaries: unknown, bars: { [string]: Bar }?): Judged
	local lines: { string } = {}
	local failures: { string } = {}
	local named = Metrics.readings(summaries)
	local names: { string } = {}
	for name in named do
		table.insert(names, name)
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
