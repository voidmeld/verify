--!strict

export type Summary = {
	sampleCount: number,
	invalidSampleCount: number,
	elapsedSec: number,
	p50Ms: number,
	p95Ms: number,
	p99Ms: number,
	maxMs: number,
	over50MsCount: number,
	over50MsRatio: number,
}
export type LongFrame = { phase: string, phaseElapsedSec: number, routeElapsedSec: number, dtMs: number }
export type Report = Summary & {
	signal: string,
	phases: { [string]: Summary },
	longFrames: { LongFrame },
	longFrameThresholdMs: number,
	longFrameCap: number,
	longFrameDropped: number,
	heldSampleCount: number,
	render: Report?,
	work: Report?,
}
export type FrameHealth = {
	ok: boolean,
	reason: string,
	detail: string,
	signal: string,
	sampleCount: number,
	p50Ms: number,
	p95Ms: number,
	p99Ms: number,
	maxMs: number,
	over50MsRatio: number,
}
export type Evaluation = {
	ok: boolean,
	detail: string,
	signal: string,
	attribution: string,
	environmentUnhealthy: boolean,
	renderFrameHealth: FrameHealth,
	minimumSamples: number,
	p95LimitMs: number,
	p99LimitMs: number,
	maxLimitMs: number,
	over50MsRatioLimit: number,
	setupP50LimitMs: number,
	setupMinimumSamples: number,
}

local MIN_SAMPLES, P99_LIMIT, MAX_LIMIT, OVER50_LIMIT, SETUP_P50, SETUP_MIN = 120, 80, 200, 0.05, 50, 30
local THROTTLED_P50 = 1000 / 55
local ROUTE_ONLY = table.freeze { "route" }

local function pct(sorted: { number }, f: number): number
	local n = #sorted
	return if n == 0 then 0 else sorted[math.clamp(math.ceil(n * f), 1, n)] * 1000
end

local function summarize(values: { number }, elapsedSec: number): Summary
	local sorted: { number } = {}
	local n, invalid, over50 = 0, 0, 0
	for _, v in values do
		if v ~= v or v < 0 or v == math.huge then
			invalid += 1
		else
			n += 1
			sorted[n] = v
			if v > 0.05 then
				over50 += 1
			end
		end
	end
	table.sort(sorted)
	return {
		sampleCount = n,
		invalidSampleCount = invalid,
		elapsedSec = elapsedSec,
		p50Ms = pct(sorted, 0.5),
		p95Ms = pct(sorted, 0.95),
		p99Ms = pct(sorted, 0.99),
		maxMs = if n > 0 then sorted[n] * 1000 else 0,
		over50MsCount = over50,
		over50MsRatio = if n > 0 then over50 / n else 0,
	}
end

local function sampleElapsed(values: { number }): number
	local sum = 0
	for _, dt in values do
		sum += dt
	end
	return sum
end

local function configure(measuredPhases: { string }, durationPhases: { string }, minDur: number, p95Limit: number)
	local function phaseOf(r: Report, name: string, whole: boolean?): Summary?
		return if whole then r else r.phases[name]
	end
	local function withinBudget(p: Summary?): boolean
		return p ~= nil
			and p.invalidSampleCount == 0
			and p.p95Ms <= p95Limit
			and p.p99Ms <= P99_LIMIT
			and p.maxMs <= MAX_LIMIT
			and p.over50MsRatio <= OVER50_LIMIT
	end
	local function throttled(r: Report, whole: boolean?): boolean
		for _, name in if whole then ROUTE_ONLY else measuredPhases do
			local p = phaseOf(r, name, whole)
			if p ~= nil and p.sampleCount >= MIN_SAMPLES and p.p50Ms > THROTTLED_P50 then
				return true
			end
		end
		return false
	end
	local function violationsOf(r: Report, whole: boolean?): { string }
		local v: { string } = {}
		local function add(cond: boolean, text: string)
			if cond then
				v[#v + 1] = text
			end
		end
		local function check(name: string, p: Summary)
			add(p.invalidSampleCount > 0, ("%s:invalid=%d"):format(name, p.invalidSampleCount))
			add(p.sampleCount < MIN_SAMPLES, ("%s:samples=%d"):format(name, p.sampleCount))
			add(p.p95Ms > p95Limit, ("%s:p95=%.2f"):format(name, p.p95Ms))
			add(p.p99Ms > P99_LIMIT, ("%s:p99=%.2f"):format(name, p.p99Ms))
			add(p.maxMs > MAX_LIMIT, ("%s:max=%.2f"):format(name, p.maxMs))
			add(p.over50MsRatio > OVER50_LIMIT, ("%s:over50ratio=%.4f"):format(name, p.over50MsRatio))
		end
		for _, name in if whole then ROUTE_ONLY else measuredPhases do
			local p = phaseOf(r, name, whole)
			if p == nil then
				v[#v + 1] = name .. ":missing"
			else
				check(name, p)
			end
		end
		if not whole then
			for _, name in durationPhases do
				local p = r.phases[name]
				add(p == nil, name .. ":missing")
				if p ~= nil then
					add(p.elapsedSec < minDur, ("%s:elapsed=%.3f"):format(name, p.elapsedSec))
				end
			end
		end
		return v
	end
	local function renderHealth(render: Report?, whole: boolean?): FrameHealth
		local v: { string } = if render ~= nil then violationsOf(render, whole) else {}
		local ok = render ~= nil and #v == 0
		return {
			ok = ok,
			reason = if render == nil
				then "render_not_sampled"
				elseif ok then ""
				elseif throttled(render, whole) then "render_throttled"
				else "render_budget_exceeded",
			detail = if render == nil
				then "render channel not sampled"
				elseif ok then "render frame budget holds"
				else table.concat(v, ","),
			signal = if render ~= nil then render.signal else "render",
			sampleCount = if render ~= nil then render.sampleCount else 0,
			p50Ms = if render ~= nil then render.p50Ms else 0,
			p95Ms = if render ~= nil then render.p95Ms else 0,
			p99Ms = if render ~= nil then render.p99Ms else 0,
			maxMs = if render ~= nil then render.maxMs else 0,
			over50MsRatio = if render ~= nil then render.over50MsRatio else 0,
		}
	end
	local function attribution(r: Report, whole: boolean?, frameReport: Report?): string
		local work = r.work
		if work == nil then
			return "unmeasured"
		end
		local obs, anyOver = frameReport or r, false
		for _, name in if whole then ROUTE_ONLY else measuredPhases do
			local f, c = phaseOf(obs, name, whole), phaseOf(work, name, whole)
			if (f ~= nil and f.invalidSampleCount > 0) or (c ~= nil and c.invalidSampleCount > 0) then
				return "unmeasured"
			elseif f ~= nil and not withinBudget(f) then
				anyOver = true
				if c == nil or c.sampleCount < MIN_SAMPLES or not withinBudget(c) then
					return "workload"
				end
			end
		end
		return if anyOver and throttled(obs, whole) then "throttled" elseif anyOver then "workload" else "none"
	end
	return function(r: Report, whole: boolean?): Evaluation
		local health, setup = renderHealth(r.render, whole), r.phases["setup"]
		local unhealthy = setup ~= nil and setup.sampleCount >= SETUP_MIN and setup.p50Ms > SETUP_P50
		local ok, detail: string
		if unhealthy and setup ~= nil then
			ok = false
			detail = ("environment_unhealthy signal=%s setup_samples=%d setup_elapsed=%.2fs setup_p50=%.2fms setup_p95=%.2fms setup_max=%.2fms budget_p50=%.2fms"):format(
				r.signal,
				setup.sampleCount,
				setup.elapsedSec,
				setup.p50Ms,
				setup.p95Ms,
				setup.maxMs,
				SETUP_P50
			)
		else
			local v = violationsOf(r, whole)
			if not health.ok then
				v[#v + 1] = "render:" .. health.detail
			end
			ok = #v == 0
			detail = if not ok
				then table.concat(v, ",")
				elseif whole then "route frame budget holds"
				else "phase frame budget holds"
		end
		local cause = if ok
			then "none"
			elseif r.render == nil then "unmeasured"
			else attribution(r, whole, if not health.ok then r.render else nil)
		if not ok and not unhealthy then
			detail ..= " attribution=" .. cause
		end
		return {
			ok = ok,
			detail = detail,
			signal = r.signal,
			attribution = cause,
			environmentUnhealthy = unhealthy,
			renderFrameHealth = health,
			minimumSamples = MIN_SAMPLES,
			p95LimitMs = p95Limit,
			p99LimitMs = P99_LIMIT,
			maxLimitMs = MAX_LIMIT,
			over50MsRatioLimit = OVER50_LIMIT,
			setupP50LimitMs = SETUP_P50,
			setupMinimumSamples = SETUP_MIN,
		}
	end
end

return { configure = configure, summarize = summarize, sampleElapsed = sampleElapsed }
