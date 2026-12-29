--!strict
local Types = require "./types"
local Shape = require "./shape"
local Operations = require "./operations"
local Performance = require "./performance"
local Matchers = require "./matchers"
local Provenance = require "./provenance"

local checkedNum, req, opt = Shape.checkedNumber, Shape.requiredString, Shape.optionalString

local function isNum(v: unknown): boolean
	return type(v) == "number"
end
local function copyArtifacts(v: unknown, l: string): { Types.Artifact }
	return Shape.denseRecords(v, l, "artifact", function(r): Types.Artifact
		local id = Provenance.identity(r, l)
		return {
			name = req(r.name, l .. ".name"),
			reference = req(r.reference, l .. ".reference"),
			mediaType = opt(r.mediaType, l .. ".mediaType"),
			sha256 = id.sha256,
			size = id.size,
			provenance = id.provenance,
			content = opt(r.content, l .. ".content"),
		}
	end)
end
local function fields(v: unknown): { [string]: unknown }
	return Shape.record(v, "evidence")
end
local function rows(v: unknown)
	assert(type(v) == "table" and Shape.denseRows(v, #v), "evidence requires a dense array")
	return v
end
local function optBound(v: unknown): number?
	if v == nil then
		return nil
	end
	assert(Shape.finiteNonnegative(v), "invalid performance bound")
	return checkedNum(v)
end
local function copyEvidence(v: unknown, steps: { Types.StepResult }): Types.Evidence?
	if v == nil then
		return nil
	end
	local raw = fields(v)
	local function step(i: unknown): number
		assert(
			Shape.nonnegativeInteger(i) and checkedNum(i) >= 1 and steps[checkedNum(i)] ~= nil,
			"evidence needs a recorded step"
		)
		return checkedNum(i)
	end
	local obs, cps, revs, meas = {}, {}, {}, {}
	local cpSet: { [string]: boolean } = {}
	for _, item in rows(raw.observations) do
		local r = fields(item)
		assert(r.kind == "action" or r.kind == "query", "invalid observation kind")
		obs[#obs + 1] = {
			step = step(r.step),
			kind = r.kind,
			actor = req(r.actor, "actor"),
			name = req(r.name, "name"),
			value = Operations.snapshot(r.value),
			input = Operations.snapshot(r.input),
		}
	end
	for _, item in rows(raw.checkpoints) do
		local r = fields(item)
		local arts = copyArtifacts(r.artifacts, "checkpoint artifacts")
		assert(#arts > 0, "checkpoint needs evidence")
		local actor, name = req(r.actor, "actor"), req(r.name, "name")
		local key = actor .. "\0" .. name
		assert(not cpSet[key], "duplicate checkpoint")
		cpSet[key] = true
		cps[#cps + 1] = { step = step(r.step), actor = actor, name = name, artifacts = arts }
	end
	for _, item in rows(raw.reviews) do
		local r = fields(item)
		local actor, cp = req(r.actor, "actor"), req(r.checkpoint, "checkpoint")
		assert(cpSet[actor .. "\0" .. cp], "review needs bound checkpoint")
		local j = fields(r.judgment)
		assert(j.status == "passed" or j.status == "failed" or j.status == "unreviewed", "invalid judgment status")
		local b = Provenance.reviewBinding(r, "review")
		revs[#revs + 1] = {
			kind = b.kind,
			judged = b.judged,
			step = step(r.step),
			actor = actor,
			checkpoint = cp,
			criterion = req(r.criterion, "criterion"),
			judgment = { status = j.status, reviewer = req(j.reviewer, "reviewer"), detail = req(j.detail, "detail") },
		}
	end
	for _, item in rows(raw.measurements) do
		local r = fields(item)
		local inp, lim = fields(r.input), fields(r.limits)
		local ctx = fields(inp.context)
		assert(ctx.timing == "observed" or ctx.timing == "simulated", "invalid timing")
		local series: Performance.Series? = nil
		if inp.series ~= nil then
			local col: Performance.Series = {}
			series = col
			for name, runs in fields(inp.series) do
				local cr: { { number } } = {}
				for _, run in rows(runs) do
					cr[#cr + 1] = Shape.denseNumbers(run, isNum, "invalid series value")
				end
				col[name] = cr
			end
		end
		local cInp: Performance.Input = {
			samples = Shape.denseNumbers(inp.samples, Shape.finiteNonnegative, "invalid performance sample"),
			unit = req(inp.unit, "unit"),
			threshold = optBound(inp.threshold),
			percentiles = if inp.percentiles ~= nil
				then Shape.denseNumbers(inp.percentiles, isNum, "invalid performance percentile")
				else nil,
			series = series,
			context = {
				environment = req(ctx.environment, "environment"),
				signal = req(ctx.signal, "signal"),
				timing = ctx.timing,
			},
		}
		assert(Shape.nonnegativeInteger(lim.minimumSamples), "invalid minimum samples")
		local cLim: Performance.Limits = {
			unit = req(lim.unit, "unit"),
			minimumSamples = checkedNum(lim.minimumSamples),
			p50 = optBound(lim.p50),
			p95 = optBound(lim.p95),
			p99 = optBound(lim.p99),
			maximum = optBound(lim.maximum),
			threshold = optBound(lim.threshold),
			aboveThresholdRatio = optBound(lim.aboveThresholdRatio),
			measureOnly = if lim.measureOnly == true then true else nil,
		}
		local ev = Performance.evaluate(Performance.summarize(cInp), cLim)
		assert(Matchers.deepEqual(ev, r.evaluation), "performance evaluation mismatch")
		meas[#meas + 1] = {
			step = step(r.step),
			actor = req(r.actor, "actor"),
			name = req(r.name, "name"),
			input = cInp,
			limits = cLim,
			evaluation = ev,
		}
	end
	return { observations = obs, checkpoints = cps, reviews = revs, measurements = meas }
end
return { artifacts = copyArtifacts, evidence = copyEvidence }
