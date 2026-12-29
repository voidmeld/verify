--!strict

local Assess = require "./assess"
local Performance = require "../core/performance"
local Types = require "./types"

type Clock = Types.Clock
type Heap = Types.Heap
type Host = Types.Host
type Invalid = Types.Invalid
type Phase = Types.Phase
type PhaseResult = Types.PhaseResult
type Result = Types.Result
type Sampler = Types.Sampler
type Spec = Types.Spec
type Yardstick = Types.Yardstick

local BAD_CLOCK = "the clock produced an invalid sample duration"
local HEAP_ERR = "the heap probe did not return a finite non-negative reading"

local function elapsed(clock: Clock, from: number): number?
	local duration = clock() - from
	return if duration >= 0 and duration < math.huge then duration else nil
end

local function timeYardstick(clock: Clock, scale: number, tool: Yardstick, into: { number }): string?
	local iters, warm = tool.iterations or 1, tool.warmup or 0
	local function batch()
		for _ = 1, iters do
			tool.run()
		end
	end
	for i = 1, warm + tool.samples do
		local t0 = if i > warm then clock() else 0
		local ok, err: unknown = pcall(batch)
		if not ok then
			return "workload raised: " .. tostring(err)
		end
		if i > warm then
			local dt = elapsed(clock, t0)
			if dt == nil then
				return "the clock produced an invalid yardstick duration"
			end
			table.insert(into, dt * scale / iters)
		end
	end
	return nil
end

local function readHeap(h: Heap): number?
	local ok, v = pcall(h.probe)
	return if ok and type(v) == "number" and v == v and v >= 0 and v < math.huge then v else nil
end

local function contention(host: Host?, moment: string): Invalid?
	if host == nil then
		return nil
	end
	local ok, r = pcall(host.load)
	if not ok or type(r) ~= "table" then
		return nil
	end
	local avg, cores = r.average, r.cores
	if
		type(avg) ~= "number"
		or type(cores) ~= "number"
		or not (avg >= 0 and avg < math.huge and cores > 0 and cores < math.huge)
	then
		return nil
	end
	local lim = cores * (host.maximumLoadPerCore or 1)
	if avg <= lim then
		return nil
	end
	return {
		reason = "host_contended",
		detail = ("load %.2f on %g cores %s, above the allowed %.2f; rerun when the host is quiet"):format(
			avg,
			cores,
			moment,
			lim
		),
	}
end

local function samplerFor(into: Performance.Series?): Sampler
	return {
		series = function(name: string, values: { number })
			assert(type(name) == "string" and string.find(name, "%S") ~= nil, "a series needs a name")
			assert(type(values) == "table", "a series holds an array of numbers")
			Performance.checkSeries { [name] = { values } }
			if into ~= nil then
				local runs = into[name] or {}
				into[name] = runs
				table.insert(runs, table.clone(values))
			end
		end,
	}
end

local noopSampler = samplerFor(nil)

local function measure(spec: Spec, clock: Clock, started: number, setupError: string?): Result
	local scale, iters, phases: { Phase } = Types.SCALE[spec.unit], spec.iterations or 1, spec.phases or {}
	local samples: { number }, series: Performance.Series = {}, {}
	local workSampler = samplerFor(series)
	local pSamples: { { number } }, pSeries: { Performance.Series }, pSamplers: { Sampler } = {}, {}, {}
	for i in phases do
		local ps: Performance.Series = {}
		pSamples[i], pSeries[i], pSamplers[i] = {}, ps, samplerFor(ps)
	end
	local yBefore: { number }, yAfter: { number }, inv: { Invalid } = {}, {}, {}
	local failure, warmupRuns, heapBefore: number? = setupError, 0, nil

	local function finish(): Result
		local st, sum = Assess.yStats(yBefore, yAfter), Assess.summaryOf(spec, samples)
		local sp, entries: { PhaseResult } = Assess.spreadOf(sum.p50, sum.p95), {}
		for i, p in phases do
			table.insert(entries, Assess.phaseResult(spec, p, pSamples[i], pSeries[i], st))
		end
		Assess.checkSpread(inv, sp, spec.maxSpread, nil)
		if spec.yardstick ~= nil then
			for _, iss in Assess.yardstickIssues(spec.yardstick, st) do
				table.insert(inv, iss)
			end
		end
		return {
			attempts = 1,
			name = spec.name,
			unit = spec.unit,
			samples = samples,
			phases = entries,
			series = series,
			warmupRuns = warmupRuns,
			iterations = iters,
			yardstickBefore = yBefore,
			yardstickAfter = yAfter,
			summary = sum,
			spread = sp,
			invalid = inv,
			comparison = Assess.comparisonOf(spec, spec.baseline, sum, samples, st),
			failure = failure,
			elapsedSeconds = if setupError ~= nil then 0 else math.max(0, clock() - started),
		}
	end

	if failure ~= nil then
		return finish()
	end
	local acc = spec.environment.accepted
	if acc ~= nil and table.find(acc, spec.environment.observed) == nil then
		Assess.addInvalid(
			inv,
			"environment_mismatch",
			("observed environment %q is not among the accepted %s"):format(
				spec.environment.observed,
				table.concat(acc, ", ")
			)
		)
	end
	local probs = Assess.mismatches(spec)
	if #probs > 0 then
		Assess.addInvalid(inv, "baseline_mismatch", table.concat(probs, "; "))
	end
	if #inv > 0 then
		return finish()
	end
	local function contended(moment: string): boolean
		local busy = contention(spec.host, moment)
		if busy ~= nil then
			table.insert(inv, busy)
		end
		return busy ~= nil
	end
	if contended "before the samples" then
		return finish()
	end

	local function checkCall(ok: boolean, err: unknown): boolean
		if not ok then
			failure = "workload raised: " .. tostring(err)
			return false
		end
		return true
	end

	local function runBody(state: unknown, rec: boolean, fullSample: boolean): boolean
		local ok = true
		if spec.phases ~= nil then
			local durs: { number } = {}
			for i, p in phases do
				local t0 = if rec then clock() else 0
				ok = checkCall(pcall(p.run, state, if rec then pSamplers[i] else noopSampler))
				if not ok then
					break
				end
				if rec then
					local dt = elapsed(clock, t0)
					if dt == nil then
						failure, ok = BAD_CLOCK, false
						break
					end
					durs[i] = dt * scale
				end
			end
			if ok and rec then
				local total = 0
				for i, d in durs do
					table.insert(pSamples[i], d)
					total += d
				end
				table.insert(samples, total)
			end
		else
			local work, tools, t0 =
				assert(spec.workload), if rec then workSampler else noopSampler, if rec then clock() else 0
			for _ = 1, if rec then iters else 1 do
				ok = checkCall(pcall(work, state, tools))
				if not ok then
					break
				end
			end
			if ok and spec.finalize ~= nil and fullSample then
				ok = checkCall(pcall(spec.finalize, state, tools))
			end
			if ok and rec then
				local dt = elapsed(clock, t0)
				if dt == nil then
					failure, ok = BAD_CLOCK, false
				else
					table.insert(samples, dt / iters * scale)
				end
			end
		end
		return ok
	end

	local function runSample(rec: boolean): boolean
		local state: unknown = nil
		if spec.beforeSample ~= nil then
			local ok, val: unknown = pcall(spec.beforeSample)
			if not checkCall(ok, val) then
				return false
			end
			state = val
		end
		local ok = runBody(state, rec, rec or spec.warmupScope == "sample")
		if spec.afterSample ~= nil then
			local prior = failure
			local tail = if not rec then noopSampler elseif spec.phases ~= nil then pSamplers[#phases] else workSampler
			local rel = checkCall(pcall(spec.afterSample, state, tail))
			failure = prior or failure
			ok = ok and rel
		end
		return ok
	end

	for _ = 1, spec.warmup do
		if not (if spec.warmupScope == "sample" then runSample(false) else runBody(nil, false, false)) then
			return finish()
		end
		warmupRuns += 1
	end
	local heap = spec.heap
	if heap ~= nil then
		heapBefore = readHeap(heap)
		if heapBefore == nil then
			Assess.addInvalid(inv, "heap_unsupported", HEAP_ERR)
			return finish()
		end
	end
	local tool = spec.yardstick
	if tool ~= nil then
		failure = timeYardstick(clock, scale, tool, yBefore)
		if failure ~= nil then
			return finish()
		end
	end
	for _ = 1, spec.samples do
		if spec.deadlineSeconds ~= nil and clock() - started >= spec.deadlineSeconds then
			Assess.addInvalid(
				inv,
				"deadline_exceeded",
				`the {spec.deadlineSeconds} second deadline elapsed after {#samples} of {spec.samples} samples`
			)
			contended "after the samples"
			return finish()
		end
		if not runSample(true) then
			return finish()
		end
	end
	contended "after the samples"
	if tool ~= nil then
		failure = timeYardstick(clock, scale, tool, yAfter)
		if failure ~= nil then
			return finish()
		end
	end
	local res = finish()
	if heap ~= nil and failure == nil and #samples == spec.samples and heapBefore ~= nil then
		local afterHeap = readHeap(heap)
		if afterHeap ~= nil then
			res.heap = { before = heapBefore, after = afterHeap, growth = afterHeap - heapBefore, unit = heap.unit }
		else
			Assess.addInvalid(res.invalid, "heap_unsupported", HEAP_ERR)
		end
	end
	return res
end

return { timeYardstick = timeYardstick, measure = measure }
