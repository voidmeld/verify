--!strict

local Shape = require "./shape"

export type Context = { environment: string, signal: string, timing: "observed" | "simulated" }
export type Series = { [string]: { { number } } }
export type Input = {
	[string]: unknown,
	samples: { number },
	unit: string,
	context: Context,
	threshold: number?,
	percentiles: { number }?,
	series: Series?,
}
export type PercentileValue = { percentile: number, value: number }
export type Summary = {
	unit: string,
	context: Context,
	sampleCount: number,
	minimum: number?,
	mean: number?,
	total: number?,
	deviation: number?,
	p50: number?,
	p95: number?,
	p99: number?,
	percentiles: { PercentileValue }?,
	maximum: number?,
	threshold: number?,
	aboveThresholdCount: number?,
	aboveThresholdRatio: number?,
}
export type Limits = {
	[string]: unknown,
	unit: string,
	minimumSamples: number,
	p50: number?,
	p95: number?,
	p99: number?,
	maximum: number?,
	aboveThresholdRatio: number?,
	threshold: number?,
	measureOnly: boolean?,
}
export type Metric = "p50" | "p95" | "p99" | "maximum" | "aboveThresholdRatio"
export type Violation = { metric: Metric, observed: number, limit: number }
type Reason =
	"within_limits"
	| "limit_exceeded"
	| "measured"
	| "unmeasured"
	| "insufficient_samples"
	| "simulated"
	| "unit_mismatch"
	| "threshold_mismatch"
export type Evaluation = {
	status: "passed" | "failed" | "unsupported",
	reason: Reason,
	summary: Summary,
	violations: { Violation },
}

local nonnegative = Shape.finiteNonnegative

local function label(value: string, name: string)
	assert(string.find(value, "%S") ~= nil, name .. " must name its measurement context")
end

local function context(value: Context)
	label(value.environment, "environment")
	label(value.signal, "signal")
	assert(value.timing == "observed" or value.timing == "simulated", "timing must be observed or simulated")
end

local function nearestRank(sorted: { number }, percentile: number): number?
	return if #sorted == 0 then nil else sorted[math.min(#sorted, math.max(1, math.ceil(#sorted * percentile / 100)))]
end

local function checkedPercentiles(values: { number }?): { number }?
	if values == nil then
		return nil
	end
	assert(type(values) == "table" and #values > 0, "percentiles must be a nonempty array")
	local sorted: { number } = {}
	for index, value in values do
		assert(index >= 1 and index % 1 == 0 and index <= #values, "percentiles must be a dense array")
		assert(
			type(value) == "number" and value == value and value > 0 and value <= 100,
			"a percentile must be greater than 0 and at most 100"
		)
		sorted[#sorted + 1] = value
	end
	table.sort(sorted)
	for index = 2, #sorted do
		assert(sorted[index] ~= sorted[index - 1], "percentiles must be unique")
	end
	return sorted
end

local function checkedSeries(series: Series?)
	if series == nil then
		return
	end
	assert(type(series) == "table", "series must be a table")
	for name, runs in series do
		assert(type(name) == "string" and string.find(name, "%S") ~= nil, "a series needs a name")
		assert(type(runs) == "table", "a series holds an array of arrays")
		assert(Shape.denseRows(runs, #runs), "series must hold dense arrays")
		for _, values in runs do
			assert(type(values) == "table", "a series holds an array of arrays")
			assert(Shape.denseRows(values, #values), "series values must be a dense array")
			for _, value in values do
				assert(Shape.finite(value), "series values must be finite numbers")
			end
		end
	end
end

local function summarize(input: Input): Summary
	label(input.unit, "unit")
	context(input.context)
	assert(input.threshold == nil or nonnegative(input.threshold), "threshold must be finite and nonnegative")
	local requested = checkedPercentiles(input.percentiles)
	checkedSeries(input.series)
	local samples = input.samples
	assert(Shape.denseRows(samples, #samples), "samples must be a dense array")
	for _, value in samples do
		assert(nonnegative(value), "samples must be finite and nonnegative")
	end
	local count = #samples
	local sorted = table.clone(samples)
	table.sort(sorted)
	local mean, total, above, squares = 0, 0, 0, 0
	for index, value in sorted do
		total += value
		mean += (value - mean) / index
		if input.threshold ~= nil and value > input.threshold then
			above += 1
		end
	end
	for _, value in sorted do
		squares += (value - mean) ^ 2
	end
	local extra: { PercentileValue }? = nil
	if requested ~= nil then
		local collected: { PercentileValue } = {}
		extra = collected
		for _, percentile in requested do
			local value = nearestRank(sorted, percentile)
			if value ~= nil then
				collected[#collected + 1] = { percentile = percentile, value = value }
			end
		end
	end
	local hasThreshold = input.threshold ~= nil and count > 0
	return {
		unit = input.unit,
		context = table.clone(input.context),
		sampleCount = count,
		minimum = sorted[1],
		mean = if count > 0 then mean else nil,
		total = if count > 0 then total else nil,
		deviation = if count > 0 then math.sqrt(squares / count) else nil,
		p50 = nearestRank(sorted, 50),
		p95 = nearestRank(sorted, 95),
		p99 = nearestRank(sorted, 99),
		percentiles = extra,
		maximum = sorted[count],
		threshold = input.threshold,
		aboveThresholdCount = if hasThreshold then above else nil,
		aboveThresholdRatio = if hasThreshold then above / count else nil,
	}
end

local function evaluate(summary: Summary, limits: Limits): Evaluation
	label(summary.unit, "unit")
	label(limits.unit, "limit unit")
	context(summary.context)
	assert(Shape.nonnegativeInteger(summary.sampleCount), "sampleCount must be a whole count")
	assert(
		Shape.nonnegativeInteger(limits.minimumSamples) and limits.minimumSamples >= 1,
		"minimumSamples must be a positive whole count"
	)
	local checks: { { metric: Metric, observed: number?, limit: number? } } = {
		{ metric = "p50", observed = summary.p50, limit = limits.p50 },
		{ metric = "p95", observed = summary.p95, limit = limits.p95 },
		{ metric = "p99", observed = summary.p99, limit = limits.p99 },
		{ metric = "maximum", observed = summary.maximum, limit = limits.maximum },
		{ metric = "aboveThresholdRatio", observed = summary.aboveThresholdRatio, limit = limits.aboveThresholdRatio },
	}
	local declared = 0
	for _, check in checks do
		assert(check.observed == nil or nonnegative(check.observed), "observed metrics must be finite and nonnegative")
		if check.limit ~= nil then
			assert(nonnegative(check.limit), "limits must be finite and nonnegative")
			declared += 1
		end
	end
	assert(declared > 0 or limits.measureOnly == true, "at least one performance limit is required")
	if limits.aboveThresholdRatio ~= nil then
		assert(limits.aboveThresholdRatio <= 1, "ratio limit must not exceed one")
		assert(nonnegative(limits.threshold), "ratio limit requires a finite nonnegative threshold")
	end
	local reason: Reason? = if summary.sampleCount == 0
		then "unmeasured"
		elseif summary.context.timing == "simulated" then "simulated"
		elseif summary.unit ~= limits.unit then "unit_mismatch"
		elseif summary.sampleCount < limits.minimumSamples then "insufficient_samples"
		elseif limits.aboveThresholdRatio ~= nil and summary.threshold ~= limits.threshold then "threshold_mismatch"
		else nil
	if reason ~= nil then
		return { status = "unsupported", reason = reason, summary = summary, violations = {} }
	elseif declared == 0 then
		return { status = "passed", reason = "measured", summary = summary, violations = {} }
	end
	local violations: { Violation } = {}
	for _, check in checks do
		if check.limit ~= nil then
			if check.observed == nil then
				return { status = "unsupported", reason = "unmeasured", summary = summary, violations = violations }
			elseif check.observed > check.limit then
				violations[#violations + 1] = { metric = check.metric, observed = check.observed, limit = check.limit }
			end
		end
	end
	return {
		status = if #violations == 0 then "passed" else "failed",
		reason = if #violations == 0 then "within_limits" else "limit_exceeded",
		summary = summary,
		violations = violations,
	}
end

return { summarize = summarize, evaluate = evaluate, checkSeries = checkedSeries }
