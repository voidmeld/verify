--!strict

local Core = require "../core"
local Cloud = require "./open-cloud"
local Bundle = require "./cloud-bundle"
local Direct = require "./cloud-direct"
local Planner = require "./cloud-plan"
local Wire = require "./wire"

export type Group = Planner.Group
export type Batch = Planner.Batch
export type Limits = Planner.Limits
export type Journey = Planner.Journey
export type Registry = Planner.Registry
export type Candidate = Planner.Candidate
export type Audit = Planner.Audit
export type Timing = Planner.Timing
export type Timings = Planner.Timings
export type Portability = Planner.Portability
export type Build = Bundle.Options
export type Project = Bundle.Project
export type Plan = { batches: { Batch }, covered: { [string]: { Group } }, paths: { string } }
export type Partition = { valid: { [string]: Core.Report }, invalid: { [string]: string } }
export type Observation = { source: string, spec: string, journey: string?, report: Core.Report, seconds: number }
type Results = { [string]: Observation }
type Host = (Cloud.BundleInput) -> { Cloud.BatchResult }
type Register = (Registry, string, string?, Core.Report, Observation, Observation, string) -> ()
type Receive = (number, Cloud.BatchResult) -> ()

local function trial(
	id: string,
	spec: string,
	journey: string?,
	cases: { string }?,
	seconds: number,
	bytes: number
): Group
	assert(journey or cases == nil, "whole specs cannot select cases")
	return {
		id = id,
		paths = { spec },
		journey = journey,
		cases = cases,
		proof = { source = Planner.source(spec, journey), ids = "", seconds = seconds, bytes = bytes },
	}
end

local function plan(groups: { Group }, commit: string, limits: Limits): Plan
	local pending, covered = Planner.coalesce(groups)
	local batches = Planner.pack(pending, commit, limits)
	local paths: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, group in pending do
		local p = group.paths[1]
		if not seen[p] then
			seen[p] = true
			paths[#paths + 1] = p
		end
	end
	return { batches = batches, covered = covered, paths = paths }
end

local function partsOf(batch: Batch, report: Core.Report): ({ Core.Report }, { [string]: string })
	local checked = Core.decode(report)
	local env = checked.environment
	assert(
		checked.executor == "cloud" and env.commit == batch.commit and env.runId and env.runner,
		"wrong cloud candidate"
	)
	return Planner.split(checked, #batch.groups), env
end

local function observe(batch: Batch, report: Core.Report): Results
	local parts, env = partsOf(batch, report)
	local results: Results = {}
	for index, group in batch.groups do
		local part = parts[index]
		local seconds = tonumber(env[group.id])
		assert(seconds and seconds >= 0 and seconds < math.huge, "invalid cloud duration for " .. group.id)
		assert(part.total > 0 and not results[group.id], "missing or duplicate cloud group " .. group.id)
		part.environment = { commit = batch.commit, runtime = "roblox", runner = env.runner, runId = env.runId }
		results[group.id] = {
			source = group.proof.source,
			spec = group.paths[1],
			journey = group.journey,
			report = part,
			seconds = seconds,
		}
	end
	return results
end

local upsert: Register = function(registry, spec, journey, localRun, first, second, commit)
	local name = journey or spec
	assert(not name:find "%s" and name ~= "", "invalid cloud registration")
	local baseline = Core.decode(localRun)
	assert(
		baseline.executor == "lute" and baseline.total > 0 and baseline.passed == baseline.total,
		"expected passing local comparison"
	)
	assert(not baseline.environment.commit or baseline.environment.commit == commit, "wrong local candidate")
	local expected, source = Planner.signature(baseline, true), Planner.source(spec, journey)
	local bytes, seconds, prior: string? = 0, 0, nil
	for _, sample in { first, second } do
		assert(
			sample.source == source and sample.spec == spec and sample.journey == journey,
			"wrong cloud fixture " .. name
		)
		local report = Core.decode(sample.report)
		local env: { [string]: string } = report.environment
		assert(
			report.executor == "cloud"
				and env.commit == commit
				and type(env.runId) == "string"
				and env.runId ~= ""
				and env.runId ~= prior,
			"expected two distinct cloud runs for " .. name
		)
		assert(Planner.signature(report, true) == expected, "cloud parity failed for " .. name)
		assert(sample.seconds >= 0 and sample.seconds < math.huge, "invalid cloud duration")
		prior = env.runId
		seconds = math.max(seconds, sample.seconds)
		bytes = math.max(bytes, #Wire.encode(sample.report))
	end
	registry[name] = { source = source, ids = Planner.signature(baseline, false), seconds = seconds, bytes = bytes }
end

local register: Register = function(registry, spec, journey, localRun, first, second, commit)
	assert(not registry[journey or spec], "invalid or duplicate cloud registration")
	upsert(registry, spec, journey, localRun, first, second, commit)
end

local function serialize(registry: Registry): string
	local lines: { string } = {}
	for name, proof in registry do
		lines[#lines + 1] = ("%s\t%s\t%s\t%.3f\t%d"):format(
			name,
			proof.source,
			proof.ids,
			math.ceil(proof.seconds * 1000) / 1000,
			proof.bytes
		)
	end
	assert(#lines > 0, "empty cloud registry")
	table.sort(lines)
	return table.concat(lines, "\n") .. "\n"
end

local function partitionReports(batch: Batch, report: Core.Report, covered: { [string]: { Group } }?): Partition
	local parts, env = partsOf(batch, report)
	local valid: { [string]: Core.Report }, invalid: { [string]: string }, seen: { [string]: boolean } = {}, {}, {}
	for index, group in batch.groups do
		assert(not seen[group.id], "missing or duplicate cloud group " .. group.id)
		seen[group.id] = true
		local part = parts[index]
		local seconds, mismatch = tonumber(env[group.id]), Direct.mismatch(group, part)
		if not (seconds and seconds >= 0 and seconds < math.huge) then
			invalid[group.id] = "invalid cloud duration for " .. group.id
		elseif part.total == 0 then
			invalid[group.id] = "missing or duplicate cloud group " .. group.id
		elseif mismatch then
			invalid[group.id] = mismatch
		else
			part.environment = { commit = batch.commit, runtime = "roblox", runner = env.runner, runId = env.runId }
			valid[group.id] = part
			if covered and covered[group.id] then
				for _, journey in covered[group.id] do
					local selected = Planner.selector(part, journey)
					if selected ~= nil then
						valid[journey.id] = selected
					end
				end
			end
		end
	end
	return { valid = valid, invalid = invalid }
end

local function recordTimings(timings: Planner.Timings, batch: Batch, report: Core.Report): number
	local valid, count = partitionReports(batch, report).valid, 0
	for _, group in batch.groups do
		local part = valid[group.id]
		if part and not group.journey then
			local seconds = assert(tonumber(report.environment[group.id]))
			timings[group.paths[1]] = { seconds = seconds, bytes = #Wire.encode(part) }
			count += 1
		end
	end
	return count
end

local function reports(batch: Batch, report: Core.Report, covered: { [string]: { Group } }?): { [string]: Core.Report }
	local partitioned = partitionReports(batch, report, covered)
	for _, group in batch.groups do
		local reason = partitioned.invalid[group.id]
		assert(reason == nil, reason or "")
	end
	return partitioned.valid
end

local function deliver(batch: Core.PlanBatch, group: Group, report: Core.Report, commit: string): Core.Report
	local unit = batch.units[1]
	assert(
		#batch.units == 1
			and #(unit.requires or {}) == 0
			and #group.paths == 1
			and (group.journey or not group.cases)
			and unit.locator == group.paths[1]
			and unit.id == group.id .. ":" .. unit.locator,
		"wrong cloud worker batch"
	)
	local checked = Core.decode(report)
	assert(
		checked.executor == "cloud"
			and checked.environment.commit == commit
			and checked.total > 0
			and not Direct.mismatch(group, checked),
		"wrong cloud worker report"
	)
	if group.cases then
		assert(checked.total == #group.cases, "wrong cloud worker cases")
		for index, id in group.cases do
			assert(checked.results[index].id == id, "wrong cloud worker cases")
		end
	end
	return checked
end

export type DispatchOptions = { timeoutSeconds: number? }
local function dispatch(
	host: Host,
	places: { Cloud.Place },
	bundle: string,
	batches: { Batch },
	runId: string,
	receive: Receive?,
	options: DispatchOptions?
): { Cloud.BatchResult }
	assert(runId ~= "" and #places > 0 and #batches > 0, "expected a cloud run, runners and batches")
	local versions: { [string]: string } = {}
	for _, place in places do
		assert(not versions[place.placeId], "duplicate cloud runner")
		versions[place.placeId] = place.versionId
	end
	local input: Cloud.BundleInput = {
		entry = "Checks",
		bundle = bundle,
		timeoutSeconds = if options then options.timeoutSeconds else nil,
		batches = {},
	}
	for index, batch in batches do
		assert(batch.commit == batches[1].commit and #batch.groups > 0, "inconsistent cloud plan")
		local groups: { unknown } = table.create(#batch.groups)
		for j, g in batch.groups do
			groups[j] = { id = g.id, paths = g.paths, journey = g.journey, cases = g.cases }
		end
		input.batches[index] =
			{ runId = runId .. "-" .. index, payload = { commit = batch.commit, versions = versions, groups = groups } }
	end
	input.onBatch = function(index: number, result: Cloud.BatchResult)
		local outcome = result.outcome
		local report = outcome.report
		assert(outcome.runId == input.batches[index].runId, "wrong cloud run")
		if report then
			local env = report.environment
			assert(
				outcome.status == "returned"
					and report.executor == "cloud"
					and env.runId == outcome.runId
					and env.commit == batches[index].commit
					and versions[env.runner],
				"wrong cloud report"
			)
		end
		if receive then
			receive(index, result)
		end
	end
	return host(input)
end

return {
	trial = trial,
	plan = plan,
	pack = Planner.pack,
	balance = Planner.balance,
	select = Planner.select,
	read = Planner.read,
	serialize = serialize,
	register = register,
	upsert = upsert,
	audit = Planner.audit,
	prune = Planner.prune,
	observe = observe,
	signature = Planner.signature,
	source = Planner.source,
	build = Bundle.build,
	factory = Bundle.factory,
	resolve = Bundle.resolve,
	archive = Bundle.archive,
	document = Bundle.document,
	dispatch = dispatch,
	reports = reports,
	partitionReports = partitionReports,
	deliver = deliver,
	portable = Direct.portable,
	readTimings = Direct.readTimings,
	serializeTimings = Direct.serializeTimings,
	recordTimings = recordTimings,
	direct = Direct.group,
	selectDirect = Direct.select,
}
