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

export type LongFrame = {
	phase: string,
	phaseElapsedSec: number,
	routeElapsedSec: number,
	dtMs: number,
}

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

local MINIMUM_SAMPLES = 120

local P99_LIMIT_MS = 80
local MAX_LIMIT_MS = 200
local OVER_50_MS_RATIO_LIMIT = 0.05
local SETUP_P50_LIMIT_MS = 50
local SETUP_MINIMUM_SAMPLES = 30
local RENDER_LABEL = "render"
local ATTRIBUTION_NONE = "none"
local ATTRIBUTION_THROTTLED = "throttled"
local ATTRIBUTION_WORKLOAD = "workload"
local ATTRIBUTION_UNMEASURED = "unmeasured"
local ENVIRONMENT_UNHEALTHY_REASON = "environment_unhealthy"
local RENDER_THROTTLED_REASON = "render_throttled"
local RENDER_BUDGET_EXCEEDED_REASON = "render_budget_exceeded"
local RENDER_NOT_SAMPLED_REASON = "render_not_sampled"
local THROTTLED_P50_LIMIT_MS = 1000 / 55

local SETUP_PHASE = "setup"
local function percentile(sorted: { number }, fraction: number): number
	if #sorted == 0 then
		return 0
	end
	local index = math.clamp(math.ceil(#sorted * fraction), 1, #sorted)
	return sorted[index]
end

local function summarize(values: { number }, elapsedSec: number): Summary
	local sorted: { number } = {}
	local invalidSampleCount = 0
	for _, value in values do
		if value ~= value or value < 0 or value == math.huge then
			invalidSampleCount += 1
		else
			table.insert(sorted, value)
		end
	end
	table.sort(sorted)
	local over50MsCount = 0
	for _, dt in sorted do
		if dt > 0.05 then
			over50MsCount += 1
		end
	end
	return {
		sampleCount = #sorted,
		invalidSampleCount = invalidSampleCount,
		elapsedSec = elapsedSec,
		p50Ms = percentile(sorted, 0.5) * 1000,
		p95Ms = percentile(sorted, 0.95) * 1000,
		p99Ms = percentile(sorted, 0.99) * 1000,
		maxMs = if #sorted > 0 then sorted[#sorted] * 1000 else 0,
		over50MsCount = over50MsCount,
		over50MsRatio = if #sorted > 0 then over50MsCount / #sorted else 0,
	}
end

local function sampleElapsed(values: { number }): number
	local elapsedSec = 0
	for _, dt in values do
		elapsedSec += dt
	end
	return elapsedSec
end

local function configure(
	measuredPhasesConfig: { string },
	durationPhases: { string },
	minimumDuration: number,
	P95_LIMIT_MS: number
)
	local function phaseViolations(report: Report, wholeRoute: boolean?): { string }
		local violations = {}
		local measuredPhases: { string } = if wholeRoute then { "route" } else measuredPhasesConfig
		for _, name in measuredPhases do
			local phase = if wholeRoute then report else report.phases[name]
			if phase == nil then
				table.insert(violations, name .. ":missing")
			else
				if phase.invalidSampleCount > 0 then
					table.insert(violations, ("%s:invalid=%d"):format(name, phase.invalidSampleCount))
				end
				if phase.sampleCount < MINIMUM_SAMPLES then
					table.insert(violations, ("%s:samples=%d"):format(name, phase.sampleCount))
				end
				if phase.p95Ms > P95_LIMIT_MS then
					table.insert(violations, ("%s:p95=%.2f"):format(name, phase.p95Ms))
				end
				if phase.p99Ms > P99_LIMIT_MS then
					table.insert(violations, ("%s:p99=%.2f"):format(name, phase.p99Ms))
				end
				if phase.maxMs > MAX_LIMIT_MS then
					table.insert(violations, ("%s:max=%.2f"):format(name, phase.maxMs))
				end
				if phase.over50MsRatio > OVER_50_MS_RATIO_LIMIT then
					table.insert(violations, ("%s:over50ratio=%.4f"):format(name, phase.over50MsRatio))
				end
			end
		end
		local deathPhases: { string } = if wholeRoute then {} else durationPhases
		for _, name in deathPhases do
			local phase = report.phases[name]
			if phase == nil then
				table.insert(violations, name .. ":missing")
			elseif phase.elapsedSec < minimumDuration then
				table.insert(violations, ("%s:elapsed=%.3f"):format(name, phase.elapsedSec))
			end
		end
		return violations
	end

	local function sustainedThrottle(report: Report, wholeRoute: boolean?): boolean
		local measuredPhases: { string } = if wholeRoute then { "route" } else measuredPhasesConfig
		for _, name in measuredPhases do
			local phase = if wholeRoute then report else report.phases[name]
			if phase ~= nil and phase.sampleCount >= MINIMUM_SAMPLES and phase.p50Ms > THROTTLED_P50_LIMIT_MS then
				return true
			end
		end
		return false
	end

	local function renderFrameHealth(render: Report?, wholeRoute: boolean?): FrameHealth
		if render == nil then
			return {
				ok = false,
				reason = RENDER_NOT_SAMPLED_REASON,
				detail = "render channel not sampled",
				signal = RENDER_LABEL,
				sampleCount = 0,
				p50Ms = 0,
				p95Ms = 0,
				p99Ms = 0,
				maxMs = 0,
				over50MsRatio = 0,
			}
		end
		local report = render
		local violations = phaseViolations(report, wholeRoute)
		return {
			ok = #violations == 0,
			reason = if #violations == 0
				then ""
				elseif sustainedThrottle(report, wholeRoute) then RENDER_THROTTLED_REASON
				else RENDER_BUDGET_EXCEEDED_REASON,
			detail = if #violations == 0 then "render frame budget holds" else table.concat(violations, ","),
			signal = report.signal,
			sampleCount = report.sampleCount,
			p50Ms = report.p50Ms,
			p95Ms = report.p95Ms,
			p99Ms = report.p99Ms,
			maxMs = report.maxMs,
			over50MsRatio = report.over50MsRatio,
		}
	end

	local function withinBudget(phase: Summary?): boolean
		return phase ~= nil
			and phase.invalidSampleCount == 0
			and phase.p95Ms <= P95_LIMIT_MS
			and phase.p99Ms <= P99_LIMIT_MS
			and phase.maxMs <= MAX_LIMIT_MS
			and phase.over50MsRatio <= OVER_50_MS_RATIO_LIMIT
	end

	local function attribution(report: Report, wholeRoute: boolean?, frameReport: Report?): string
		local work = report.work
		if work == nil then
			return ATTRIBUTION_UNMEASURED
		end
		local measured: { string } = if wholeRoute then { "route" } else measuredPhasesConfig
		local observed = frameReport or report
		local anyOver = false
		for _, name in measured do
			local frame = if wholeRoute then observed else observed.phases[name]
			local cost = if wholeRoute then work else work.phases[name]
			if (frame ~= nil and frame.invalidSampleCount > 0) or (cost ~= nil and cost.invalidSampleCount > 0) then
				return ATTRIBUTION_UNMEASURED
			end
			if frame ~= nil and not withinBudget(frame) then
				anyOver = true
				if cost == nil or cost.sampleCount < MINIMUM_SAMPLES or not withinBudget(cost) then
					return ATTRIBUTION_WORKLOAD
				end
			end
		end
		return if anyOver and sustainedThrottle(observed, wholeRoute)
			then ATTRIBUTION_THROTTLED
			elseif anyOver then ATTRIBUTION_WORKLOAD
			else ATTRIBUTION_NONE
	end

	local function evaluate(report: Report, wholeRoute: boolean?): Evaluation
		local health = renderFrameHealth(report.render, wholeRoute)
		local setup = report.phases[SETUP_PHASE]
		local environmentUnhealthy = setup ~= nil
			and setup.sampleCount >= SETUP_MINIMUM_SAMPLES
			and setup.p50Ms > SETUP_P50_LIMIT_MS
		local detail: string
		local ok: boolean
		if environmentUnhealthy then
			local phase = setup
			ok = false
			detail = ("%s signal=%s setup_samples=%d setup_elapsed=%.2fs setup_p50=%.2fms setup_p95=%.2fms setup_max=%.2fms budget_p50=%.2fms"):format(
				ENVIRONMENT_UNHEALTHY_REASON,
				report.signal,
				phase.sampleCount,
				phase.elapsedSec,
				phase.p50Ms,
				phase.p95Ms,
				phase.maxMs,
				SETUP_P50_LIMIT_MS
			)
		else
			local violations = phaseViolations(report, wholeRoute)
			if not health.ok then
				table.insert(violations, "render:" .. health.detail)
			end
			ok = #violations == 0
			detail = if not ok
				then table.concat(violations, ",")
				elseif wholeRoute then "route frame budget holds"
				else "phase frame budget holds"
		end
		local cause = if ok
			then ATTRIBUTION_NONE
			elseif report.render == nil then ATTRIBUTION_UNMEASURED
			else attribution(report, wholeRoute, if not health.ok then report.render else nil)
		if not ok and not environmentUnhealthy then
			detail ..= " attribution=" .. cause
		end
		return {
			ok = ok,
			detail = detail,
			signal = report.signal,
			attribution = cause,
			environmentUnhealthy = environmentUnhealthy,
			renderFrameHealth = health,
			minimumSamples = MINIMUM_SAMPLES,
			p95LimitMs = P95_LIMIT_MS,
			p99LimitMs = P99_LIMIT_MS,
			maxLimitMs = MAX_LIMIT_MS,
			over50MsRatioLimit = OVER_50_MS_RATIO_LIMIT,
			setupP50LimitMs = SETUP_P50_LIMIT_MS,
			setupMinimumSamples = SETUP_MINIMUM_SAMPLES,
		}
	end

	return evaluate
end
return { configure = configure, summarize = summarize, sampleElapsed = sampleElapsed }
