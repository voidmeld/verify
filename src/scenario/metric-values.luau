--!strict

local Shape = require "../core/shape"

export type Summary = {
	count: number,
	mean: number,
	p90: number,
	max: number,
	over: number,
	min: number?,
	threshold: number?,
}
export type Limit = {
	read mean: number?,
	read p90: number?,
	read max: number?,
	read over: number?,
	read min: number?,
	read count: number?,
}

local FIELDS: { [string]: boolean } = { mean = true, p90 = true, max = true, over = true, min = true, count = true }

local function asNum(value: unknown): number?
	return if type(value) == "number" and value == value then value else nil
end

local function limitOf(label: string, raw: unknown): Limit
	local fields = Shape.record(raw, label)
	for field, value in fields do
		assert(FIELDS[field], ("%s has an unknown limit %s"):format(label, field))
		assert(Shape.finite(value), ("%s %s must be a finite number"):format(label, field))
	end
	local limit: Limit = {
		mean = asNum(fields.mean),
		p90 = asNum(fields.p90),
		max = asNum(fields.max),
		over = asNum(fields.over),
		min = asNum(fields.min),
		count = asNum(fields.count),
	}
	assert(limit.count == nil or Shape.nonnegativeInteger(limit.count), label .. " count must be a whole number")
	assert(limit.min == nil or limit.max == nil or limit.min <= limit.max, label .. " has a min above its max")
	return table.freeze(limit)
end

local function shown(value: number): string
	return ("%.10g"):format(value)
end

local function judge(name: string, summary: Summary, limit: Limit): (boolean, string?)
	if limit.over ~= nil and summary.threshold == nil then
		return false, name .. " was reduced without the threshold that its over limit needs"
	end
	local required = limit.count or 1
	if not (summary.count >= required) then
		return false, ("%s has %s of %s required samples"):format(name, shown(summary.count), shown(required))
	elseif summary.count == 0 then
		return true, nil
	elseif summary.mean ~= summary.mean then
		return false, name .. " has a sample that is not a number"
	end
	local broken: { string } = {}
	local function under(field: string, value: number, most: number?)
		if most ~= nil and not (value <= most) then
			broken[#broken + 1] = ("%s %s=%s over the limit %s"):format(name, field, shown(value), shown(most))
		end
	end
	under("mean", summary.mean, limit.mean)
	under("p90", summary.p90, limit.p90)
	under("max", summary.max, limit.max)
	under("over", summary.over, limit.over)
	if limit.min ~= nil then
		if summary.min == nil then
			broken[#broken + 1] = name .. " was published without its minimum"
		elseif not (summary.min >= limit.min) then
			broken[#broken + 1] = ("%s min=%s under the limit %s"):format(name, shown(summary.min), shown(limit.min))
		end
	end
	if #broken > 0 then
		return false, table.concat(broken, "; ")
	end
	return true, nil
end

local function summaryOf(raw: unknown): Summary?
	if type(raw) ~= "table" then
		return nil
	end
	local row = Shape.stringFields(raw)
	local count, mean, p90, max, over =
		asNum(row.count), asNum(row.mean), asNum(row.p90), asNum(row.max), asNum(row.over)
	local min, threshold = asNum(row.min), asNum(row.threshold)
	if count == nil or mean == nil or p90 == nil or max == nil or over == nil then
		return nil
	elseif (row.min ~= nil and min == nil) or (row.threshold ~= nil and threshold == nil) then
		return nil
	end
	return { count = count, mean = mean, p90 = p90, max = max, over = over, min = min, threshold = threshold }
end

local function summaries(raw: unknown): ({ [string]: Summary }, { string })
	local found: { [string]: Summary } = {}
	local malformed: { string } = {}
	if type(raw) == "table" then
		for name, value in raw do
			local summary = summaryOf(value)
			if type(name) == "string" and summary ~= nil then
				found[name] = summary
			else
				malformed[#malformed + 1] = tostring(name)
			end
		end
	end
	table.sort(malformed)
	return found, malformed
end

return table.freeze { limitOf = limitOf, judge = judge, summaries = summaries }
