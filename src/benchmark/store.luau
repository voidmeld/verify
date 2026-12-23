--!strict

local Core = require "../core"
local Performance = require "../core/performance"
local Shape = require "../core/shape"
local Types = require "./types"

export type StoredMeasurement = { name: string, unit: string, environment: string, samples: { number } }
export type Stored = { schemaVersion: number, name: string, measurements: { StoredMeasurement } }
export type CompareMetric = "p50" | "p95" | "p99" | "maximum"
export type SpreadMetric = "p50" | "p95" | "p99" | "maximum" | "mean"
export type Rule = { ratio: number, floor: number, metric: CompareMetric? }
export type SpreadOptions = { metric: SpreadMetric? }
export type SpreadSummary = { runs: number, noise: { Noise }, incomplete: { string } }
export type CompareOptions = {
	rule: Rule,
	rules: { [string]: Rule }?,
	minimumSamples: number?,
	executor: string?,
	now: (() -> number)?,
}

export type Noise = {
	name: string,
	unit: string,
	runs: number,
	metric: SpreadMetric,
	values: { number },
	minimum: number,
	maximum: number,
	median: number,
	mean: number,
	deviation: number,
	relativeRange: number?,
}

local SCHEMA_VERSION = 1
local CMETRICS: { [string]: boolean } = { p50 = true, p95 = true, p99 = true, maximum = true }
local SMETRICS: { [string]: boolean } = { p50 = true, p95 = true, p99 = true, maximum = true, mean = true }
local PCTS: { [string]: number } = { p50 = 50, p95 = 95, p99 = 99 }

local function noop() end

local function decode(value: unknown): Stored
	assert(type(value) == "table", "a stored run must be a table")
	local raw = Shape.stringFields(value)
	assert(raw.schemaVersion == SCHEMA_VERSION, "unsupported stored run schema version")
	local rows = raw.measurements
	assert(type(rows) == "table" and #rows > 0, "a stored run needs measurements")
	local out: { StoredMeasurement }, seen: { [string]: boolean } = {}, {}
	for i, item in rows do
		assert(type(item) == "table", "a stored measurement must be a table")
		local row = Shape.stringFields(item)
		local name = Shape.nonemptyText(row.name, "measurement name")
		assert(not seen[name], ("stored measurement %q is listed twice"):format(name))
		seen[name] = true
		local listed = row.samples
		assert(type(listed) == "table" and #listed > 0, "stored samples must not be empty")
		local samples: { number } = {}
		for pos, s in listed do
			assert(pos == #samples + 1, "stored samples must be a dense array")
			table.insert(samples, Shape.nonnegativeNumber(s, "stored sample"))
		end
		assert(i == #out + 1, "stored measurements must be a dense array")
		table.insert(out, {
			name = name,
			unit = Shape.nonemptyText(row.unit, "measurement unit"),
			environment = Shape.nonemptyText(row.environment, "measurement environment"),
			samples = samples,
		})
	end
	return { schemaVersion = SCHEMA_VERSION, name = Shape.nonemptyText(raw.name, "stored run name"), measurements = out }
end

local function metricOf(m: StoredMeasurement, metric: SpreadMetric): number
	local s = m.samples
	local n = #s
	assert(n > 0, "stored measurement requires a sample")
	if metric == "mean" then
		local mean = 0
		for i, v in s do
			mean += (v - mean) / i
		end
		return mean
	elseif metric == "maximum" then
		local hi = s[1]
		for i = 2, n do
			hi = math.max(hi, s[i])
		end
		return hi
	end
	local sorted = table.clone(s)
	table.sort(sorted)
	return sorted[math.min(n, math.max(1, math.ceil(n * PCTS[metric] / 100)))]
end

local function indexOf(run: Stored): { [string]: StoredMeasurement }
	local byName: { [string]: StoredMeasurement } = {}
	for _, m in run.measurements do
		byName[m.name] = m
	end
	return byName
end

local function checkRule(r: Rule, lbl: string)
	assert(type(r) == "table", lbl .. " must be a table")
	assert(
		type(r.ratio) == "number" and r.ratio >= 1 and r.ratio < math.huge,
		lbl .. ".ratio must be finite and at least one"
	)
	Shape.nonnegativeNumber(r.floor, lbl .. ".floor")
	assert(r.metric == nil or CMETRICS[r.metric], lbl .. ".metric must be p50, p95, p99 or maximum")
end

local function failIf(bad: boolean, msg: string)
	if bad then
		error(msg, 0)
	end
end

local function compare(baseline: Stored, candidate: Stored, opts: CompareOptions): Core.Report
	local left, right = decode(baseline), decode(candidate)
	checkRule(opts.rule, "rule")
	if opts.rules ~= nil then
		for name, rule in opts.rules do
			checkRule(rule, ("rules[%q]"):format(name))
		end
	end
	local minSamples = opts.minimumSamples or 1
	assert(minSamples >= 1 and minSamples % 1 == 0, "minimumSamples must be a positive whole count")
	local bIdx, cIdx = indexOf(left), indexOf(right)
	local harness = Core.createHarness { now = opts.now or os.clock }
	local order: { string }, extra: { string } = {}, {}
	for _, m in left.measurements do
		table.insert(order, m.name)
	end
	for _, m in right.measurements do
		if bIdx[m.name] == nil then
			table.insert(extra, m.name)
		end
	end
	table.sort(extra)
	for _, name in extra do
		table.insert(order, name)
	end
	for _, name in order do
		harness:case(name, function(ctx)
			local bef, aft = bIdx[name], cIdx[name]
			failIf(bef == nil, ("the baseline run %q has no measurement %q"):format(left.name, name))
			failIf(aft == nil, ("the candidate run %q has no measurement %q"):format(right.name, name))
			assert(bef ~= nil and aft ~= nil)
			failIf(bef.unit ~= aft.unit, `{name} was stored in {bef.unit} and {aft.unit}`)
			failIf(
				bef.environment ~= aft.environment,
				("%s was observed in %q and %q"):format(name, bef.environment, aft.environment)
			)
			local r: Rule = if opts.rules ~= nil and opts.rules[name] ~= nil then opts.rules[name] else opts.rule
			local metric: CompareMetric = r.metric or "p50"
			local ref = metricOf(bef, metric)
			local lim = math.max(ref * r.ratio, ref + r.floor)
			ctx:step(
				("%s %s: baseline %.4g, candidate %.4g, limit %.4g %s"):format(
					name,
					metric,
					ref,
					metricOf(aft, metric),
					lim,
					aft.unit
				),
				noop
			)
			ctx:measure("compare", name, {
				samples = aft.samples,
				unit = aft.unit,
				context = { environment = aft.environment, signal = name, timing = "observed" },
			}, {
				unit = aft.unit,
				minimumSamples = minSamples,
				p50 = if metric == "p50" then lim else nil,
				p95 = if metric == "p95" then lim else nil,
				p99 = if metric == "p99" then lim else nil,
				maximum = if metric == "maximum" then lim else nil,
			})
		end)
	end
	return harness:run {
		executor = opts.executor or "benchmark-compare",
		capabilities = {},
		environment = { baseline = left.name, candidate = right.name },
	}
end

local function spread(runs: { Stored }, opts: SpreadOptions?): SpreadSummary
	assert(type(runs) == "table" and #runs >= 2, "spread needs at least two stored runs")
	local metric: SpreadMetric = if opts ~= nil and opts.metric ~= nil then opts.metric else "p50"
	assert(SMETRICS[metric], "metric must be p50, p95, p99, maximum or mean")
	local idxs: { { [string]: StoredMeasurement } }, names: { string }, known: { [string]: boolean } = {}, {}, {}
	for _, raw in runs do
		local run = decode(raw)
		table.insert(idxs, indexOf(run))
		for _, m in run.measurements do
			if not known[m.name] then
				known[m.name] = true
				table.insert(names, m.name)
			end
		end
	end
	local runCount, noise: { Noise }, incomplete: { string } = #idxs, {}, {}
	for _, name in names do
		local first: StoredMeasurement?, vals: { number } = nil, {}
		for _, idx in idxs do
			local m = idx[name]
			if m == nil then
				table.insert(incomplete, name)
				first = nil
				break
			end
			if first == nil then
				first = m
			else
				assert(
					m.unit == first.unit and m.environment == first.environment,
					`{name} differs in unit or environment between runs`
				)
			end
			table.insert(vals, metricOf(m, metric))
		end
		if first == nil then
			continue
		end
		local sum = Performance.summarize {
			samples = vals,
			unit = first.unit,
			context = { environment = first.environment, signal = name, timing = "observed" },
		}
		local mid, lo, hi, mean, dev = sum.p50, sum.minimum, sum.maximum, sum.mean, sum.deviation
		assert(mid ~= nil and lo ~= nil and hi ~= nil and mean ~= nil and dev ~= nil)
		local rng = hi - lo
		table.insert(noise, {
			name = name,
			unit = first.unit,
			runs = runCount,
			metric = metric,
			values = vals,
			minimum = lo,
			maximum = hi,
			median = mid,
			mean = mean,
			deviation = dev,
			relativeRange = if mid > 0 then rng / mid elseif rng == 0 then 0 else nil,
		})
	end
	return { runs = runCount, noise = noise, incomplete = incomplete }
end

local function push(out: { StoredMeasurement }, name: string, unit: string, env: string, samples: { number })
	table.insert(out, { name = name, unit = unit, environment = env, samples = table.clone(samples) })
end

local function store(name: string, results: { Types.Result }): Stored
	assert(type(name) == "string" and string.find(name, "%S") ~= nil, "a stored run needs a name")
	assert(#results > 0, "a stored run needs at least one result")
	local out: { StoredMeasurement } = {}
	for _, res in results do
		local env = res.summary.context.environment
		if #res.phases == 0 then
			push(out, res.name, res.unit, env, res.samples)
		end
		for _, p in res.phases do
			push(out, p.measurement, res.unit, env, p.samples)
		end
	end
	return decode { schemaVersion = SCHEMA_VERSION, name = name, measurements = out }
end

local function storeReport(name: string, report: Core.Report): Stored
	assert(type(name) == "string" and string.find(name, "%S") ~= nil, "a stored run needs a name")
	assert(type(report) == "table" and type(report.results) == "table", "a stored run needs a report")
	local out: { StoredMeasurement } = {}
	for _, res in report.results do
		if res.evidence ~= nil then
			for _, m in res.evidence.measurements do
				push(out, m.name, m.input.unit, m.input.context.environment, m.input.samples)
			end
		end
	end
	assert(#out > 0, "the report carries no measurement evidence")
	return decode { schemaVersion = SCHEMA_VERSION, name = name, measurements = out }
end

return {
	SCHEMA_VERSION = SCHEMA_VERSION,
	decode = decode,
	compare = compare,
	spread = spread,
	store = store,
	storeReport = storeReport,
}
