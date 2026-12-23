--!strict

local Random = require "../core/random"

export type Interval = {
	estimate: number?,
	lower: number?,
	upper: number?,
	resamples: number,
	valid: number,
	confidence: number,
}
export type BootstrapOptions<T> = {
	units: { T },
	statistic: (sample: { T }) -> number?,
	resamples: number?,
	seed: number,
	confidence: number?,
}

local function sorted(values: { number }): { number }
	local copy = table.clone(values)
	table.sort(copy)
	return copy
end
local function percentile(values: { number }, rank: number): number?
	assert(rank > 0 and rank <= 100, "a percentile rank is above 0 and at most 100")
	if #values == 0 then
		return nil
	end
	local ordered = sorted(values)
	return ordered[math.max(1, math.ceil(rank / 100 * #ordered))]
end
local function mean(values: { number }): number?
	if #values == 0 then
		return nil
	end
	local sum = 0
	for _, v in values do
		sum += v
	end
	return sum / #values
end
local function median(values: { number }): number?
	if #values == 0 then
		return nil
	end
	local ordered = sorted(values)
	local mid = #ordered // 2
	return if #ordered % 2 == 1 then ordered[mid + 1] else (ordered[mid] + ordered[mid + 1]) / 2
end
local function quantile(ordered: { number }, fraction: number): number
	local pos = fraction * (#ordered - 1) + 1
	local below = math.floor(pos)
	local weight = pos - below
	return ordered[below] * (1 - weight) + ordered[math.min(#ordered, below + 1)] * weight
end
local function bootstrap<T>(options: BootstrapOptions<T>): Interval
	local confidence, resamples, units = options.confidence or 0.95, options.resamples or 2000, options.units
	assert(confidence > 0 and confidence < 1, "a confidence level is between 0 and 1")
	assert(resamples >= 1 and resamples % 1 == 0, "a bootstrap needs a positive whole number of resamples")
	local interval: Interval = { resamples = resamples, valid = 0, confidence = confidence }
	if #units == 0 then
		return interval
	end
	interval.estimate = options.statistic(units)
	local gen, values: { number }, sample: { T }, valid = Random.generator(options.seed), {}, table.create(#units), 0
	for _ = 1, resamples do
		for i = 1, #units do
			sample[i] = units[gen.integer(1, #units)]
		end
		local v = options.statistic(sample)
		if v ~= nil and v == v and math.abs(v) ~= math.huge then
			valid += 1
			values[valid] = v
		end
	end
	interval.valid = valid
	if valid > 0 then
		table.sort(values)
		local tail = (1 - confidence) / 2
		interval.lower, interval.upper = quantile(values, tail), quantile(values, 1 - tail)
	end
	return interval
end

return { percentile = percentile, mean = mean, median = median, bootstrap = bootstrap }
