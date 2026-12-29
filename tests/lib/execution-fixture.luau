--!strict

local Host = require "../fake-host"

local CoreTypes = require "../../src/core/types"

local Verify = require "../../src/core"

local function caseUnit(name: string, expected: number): Host.UnitRun
	return function(harness: Verify.Harness)
		harness:case(name, function(context)
			context:expect(1):toBe(expected)
		end)
	end
end

local function passing(name: string): Host.UnitRun
	return caseUnit(name, 1)
end

local function failing(name: string): Host.UnitRun
	return caseUnit(name, 2)
end

local PLAN: Verify.PlanDraft = {
	id = "example",
	units = {
		{ id = "alpha/one", locator = "alpha/one.verify.luau", group = "alpha" },
		{ id = "alpha/two", locator = "alpha/two.verify.luau", group = "alpha" },
		{ id = "beta/one", locator = "beta/one.verify.luau", group = "beta" },
		{ id = "gamma/one", locator = "gamma/one.verify.luau", group = "gamma" },
	},
}

local QUEUE_PLAN: Verify.PlanDraft = { id = "queued-example", units = {} }

for _, entry in PLAN.units do
	table.insert(QUEUE_PLAN.units, { id = entry.id, locator = entry.locator })
end

local UNITS: { [string]: Host.UnitRun } = {}

for _, entry in PLAN.units do
	UNITS[entry.id] = passing((entry.id:gsub("/", " ")))
end

local function failingUnit(id: string): { [string]: Host.UnitRun }
	local units = table.clone(UNITS)
	units[id] = failing((id:gsub("/", " ")))
	return units
end

local function withPolicy(base: Verify.PlanDraft, policy: CoreTypes.PlanPolicyDraft): Verify.PlanDraft
	local copy = table.clone(base)
	copy.policy = policy
	return copy
end

local function run(
	plan: Verify.PlanDraft,
	host: Host.Options,
	options: Verify.ExecutionOptions?
): Verify.ExecutionReport
	return Verify.execute(plan, Host.create(host), options)
end

local function statusOf(report: Verify.Report, id: string): string?
	for _, result in report.results do
		if result.id == id then
			return result.status
		end
	end
	return nil
end

local function hasFact(execution: Verify.ExecutionReport, code: string): boolean
	for _, fact in execution.facts do
		if fact.code == code then
			return true
		end
	end
	return false
end

local function factDetail(execution: Verify.ExecutionReport, code: string): string
	for _, fact in execution.facts do
		if fact.code == code then
			return fact.detail
		end
	end
	return ""
end

return {
	PLAN = PLAN,
	QUEUE_PLAN = QUEUE_PLAN,
	UNITS = UNITS,
	passing = passing,
	failingUnit = failingUnit,
	withPolicy = withPolicy,
	run = run,
	statusOf = statusOf,
	hasFact = hasFact,
	factDetail = factDetail,
}
