--!strict

local Harness = require "../core/harness"
local Performance = require "../core/performance"
local Check = require "./check"
local Types = require "./types"

type Spec = Types.Spec
type Budget = Types.Budget
type Invalid = Types.Invalid
type Comparison = Types.Comparison
type Result = Types.Result
type Collection = Types.Collection
type CollectionResult = Types.CollectionResult

local function noop() end

local function limitsFor(s: Spec, b: Budget?): Performance.Limits
	if b == nil then
		return { unit = s.unit, minimumSamples = s.samples, measureOnly = true }
	end
	local only = b.p50 == nil and b.p95 == nil and b.p99 == nil and b.maximum == nil
	return {
		unit = s.unit,
		minimumSamples = s.samples,
		p50 = b.p50,
		p95 = b.p95,
		p99 = b.p99,
		maximum = b.maximum,
		measureOnly = only,
	}
end

local function record(
	ctx: Harness.Context,
	s: Spec,
	lbl: string,
	samples: { number },
	sum: Performance.Summary,
	ser: Performance.Series,
	b: Budget?
)
	if #samples == 0 then
		return
	end
	local inp: Performance.Input = {
		samples = samples,
		unit = s.unit,
		context = sum.context,
		percentiles = s.percentiles,
		series = if next(ser) ~= nil then ser else nil,
	}
	local ok, err: unknown = pcall(ctx.measure, ctx, "benchmark", lbl, inp, limitsFor(s, b))
	if not ok and type(err) ~= "table" then
		error(err, 0)
	end
end

local function regression(lbl: string, c: Comparison?): string?
	if c == nil or not c.regressed then
		return nil
	end
	local norm = if c.normalized then "yardstick-normalized " else ""
	return ("%s %s %.4g exceeds the %sbaseline %.4g plus tolerance (limit %.4g)"):format(
		lbl,
		c.metric,
		c.observed,
		norm,
		c.baseline,
		c.limit
	)
end

local function noteInvalid(ctx: Harness.Context, pre: string, entries: { Invalid })
	for _, e in entries do
		local miss = "measurement:" .. e.reason .. (if e.reason == "host_contended" then ` ({e.detail})` else "")
		pcall(ctx.step, ctx, `{pre}: {e.reason} ({e.detail})`, function()
			ctx:unsupported(miss)
		end)
	end
end

local function report(ctx: Harness.Context, s: Spec, res: Result)
	ctx:step(`benchmark {s.name} attempts: {res.attempts}`, noop)
	local ok = true
	for _, e in res.invalid do
		if e.reason == "host_contended" then
			ok = false
			break
		end
	end
	if s.phases == nil then
		record(ctx, s, s.name, res.samples, res.summary, res.series, if ok then s.budget else nil)
	else
		for i, e in res.phases do
			record(ctx, s, e.measurement, e.samples, e.summary, e.series, if ok then s.phases[i].budget else nil)
		end
	end
	local h = res.heap
	if h ~= nil then
		ctx:step(("heap %s: %.4g -> %.4g %s (growth %.4g)"):format(s.name, h.before, h.after, h.unit, h.growth), noop)
		local lim = if s.heap ~= nil then s.heap.maximumGrowth else nil
		if lim ~= nil and h.growth > lim then
			error(("%s heap grew %.4g %s, above the allowed %.4g"):format(s.name, h.growth, h.unit, lim), 0)
		end
	end
	for _, e in res.phases do
		local msg = regression(e.measurement, e.comparison)
			or (if e.judgment ~= nil then `{e.measurement} was refused by its judge: {e.judgment}` else nil)
		if ok and msg ~= nil then
			pcall(ctx.step, ctx, "refused " .. e.measurement, function(): ()
				error(msg, 0)
			end)
		end
	end
	local fail = (if ok then regression(s.name, res.comparison) else nil)
		or (if res.judgment ~= nil then `{s.name} was refused by its judge: {res.judgment}` else nil)
		or res.failure
	if fail ~= nil then
		error(fail, 0)
	end
	noteInvalid(ctx, "benchmark invalid", res.invalid)
	for _, e in res.phases do
		noteInvalid(ctx, "benchmark invalid " .. e.measurement, e.invalid)
	end
end

local function formatTsv(attempts: { Types.CollectionAttempt }): string
	local lines: { string } = {}
	local function row(lbl: string, vals: { number })
		local f: { string } = { lbl }
		for _, v in vals do
			table.insert(f, tostring(v))
		end
		table.insert(lines, table.concat(f, "\t"))
	end
	for i, a in attempts do
		table.insert(lines, `attempt\t{i}`)
		row("yardstick-before", a.yardstickBefore)
		row("yardstick-after", a.yardstickAfter)
		for _, iss in a.invalid do
			table.insert(lines, `invalid\t{iss.reason}\t{iss.detail}`)
		end
		for _, m in a.results do
			row(`member\t{m.name}\t{m.unit}`, m.samples)
			for _, p in m.phases do
				row(`phase\t{m.name}\t{p.name}\t{m.unit}`, p.samples)
			end
		end
	end
	return table.concat(lines, "\n")
end

local function create(run: (Spec) -> Result, collect: (Collection) -> CollectionResult)
	local function case(s: Spec): Harness.CaseOptions
		Check.check(s)
		local notes: { string } = {}
		if s.phases == nil then
			if limitsFor(s, s.budget).measureOnly == true then
				table.insert(notes, "measured only: no budget declared")
			end
		else
			for _, p in s.phases do
				if limitsFor(s, p.budget).measureOnly == true then
					table.insert(notes, "measured only: no budget declared for phase " .. p.name)
				end
			end
		end
		return {
			timeoutSeconds = if s.deadlineSeconds ~= nil then s.deadlineSeconds + 5 else nil,
			tags = s.tags,
			limitations = if #notes > 0 then notes else nil,
			run = function(ctx: Harness.Context)
				report(ctx, s, run(s))
			end,
		}
	end

	local function collectionCase(col: Collection): Harness.CaseOptions
		Check.checkCollection(col)
		return {
			run = function(ctx: Harness.Context)
				local res = collect(col)
				if res.attempts ~= nil and #res.attempts > 1 then
					ctx:attach("calibration-attempts.tsv", "text/tab-separated-values", formatTsv(res.attempts))
				end
				local firstErr: unknown = nil
				for i, r in res.results do
					local ok, err: unknown = pcall(report, ctx, col.benchmarks[i], r)
					if not ok and firstErr == nil and type(err) ~= "table" then
						firstErr = err
					end
				end
				local fail: unknown = res.failure or firstErr
				if fail ~= nil then
					error(fail, 0)
				end
				noteInvalid(ctx, "collection invalid", res.invalid)
			end,
		}
	end

	return {
		case = case,
		collection = collectionCase,
		limits = function(s: Spec): Performance.Limits
			return limitsFor(s, s.budget)
		end,
	}
end

return create
