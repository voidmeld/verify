--!strict
local Core = require "../core"
local Gate = require "../gate"
local hash = require "./hash"
local Wire = require "./wire"
local fs = require "@std/fs"

local Plan = {}
export type Proof = { source: string, ids: string, seconds: number, bytes: number }
export type Registry = { [string]: Proof }
export type Group = { id: string, paths: { string }, journey: string?, cases: { string }?, proof: Proof }
export type Batch = { commit: string, groups: { Group } }

function Plan.source(path: string, journey: string?): string
	return hash(fs.readFileToString(path) .. (if journey then "\0" .. fs.readFileToString(journey) else ""))
end

function Plan.signature(report: Core.Report, verdicts: boolean): string
	local ids: { string } = {}
	for _, row in report.results do
		table.insert(ids, Wire.encode { row.source or "", row.id, if verdicts then row.status else "" })
	end
	table.sort(ids)
	return hash(table.concat(ids, "\n"))
end

export type Journey = { path: string, spec: string, cases: { string }?, fixture: unknown? }
export type Limits = {
	seconds: number,
	bytes: number,
	fixtures: number,
	singleSeconds: number?,
	parallel: number?,
	serialSeconds: number?,
	overhead: number?,
	starts: number?,
	windowSeconds: number?,
	windows: number?,
}

local function natural(value: number): boolean
	return value > 0 and value < math.huge and value % 1 == 0
end
local function starts(limits: Limits): number
	return limits.starts or 1
end
local function window(limits: Limits): number
	return limits.windowSeconds or 0
end
local function capacity(limits: Limits): number
	return starts(limits) * (limits.windows or 1)
end
local function lastWindow(limits: Limits): number
	return capacity(limits) - starts(limits)
end
local function target(limits: Limits): number
	return capacity(limits) * limits.seconds - starts(limits) * window(limits)
end

local function validate(groups: { Group }, commit: string, limits: Limits)
	assert(
		commit ~= "" and natural(limits.bytes) and natural(limits.fixtures) and natural(limits.parallel or 1),
		"invalid cloud limits"
	)
	assert(
		limits.seconds > 0
			and limits.seconds < math.huge
			and (limits.overhead or 0) >= 0
			and (limits.singleSeconds or limits.seconds) >= limits.seconds
			and (limits.singleSeconds or limits.seconds) < math.huge,
		"invalid cloud duration"
	)
	if limits.windows then
		assert(
			natural(limits.windows)
				and natural(starts(limits))
				and window(limits) > 0
				and window(limits) < limits.seconds,
			"invalid start windows"
		)
	end
	local seen: { [string]: boolean } = { commit = true, runtime = true, runner = true, runId = true }
	for _, group in groups do
		assert(
			group.id ~= "" and not seen[group.id] and #group.paths == 1 and group.paths[1] ~= "",
			"invalid or duplicate cloud group " .. group.id
		)
		assert(group.journey or not group.cases, "whole specs cannot select cases")
		if group.cases then
			local ids: { [string]: boolean } = {}
			assert(#group.cases > 0, "empty cloud journey")
			for _, id in group.cases do
				assert(id ~= "" and not ids[id], "invalid cloud journey case")
				ids[id] = true
			end
		end
		assert(group.proof.seconds >= 0 and natural(group.proof.bytes), "invalid cloud measurement " .. group.id)
		seen[group.id] = true
	end
end
function Plan.read(text: string): Registry
	local proofs: Registry = {}
	for line in text:gmatch "[^\n]+" do
		local path, source, ids, seconds, bytes = line:match "^(%S+)\t(%x+)\t(%x+)\t([%d%.]+)\t(%d+)$"
		assert(
			path and source and ids and not proofs[path] and #source == 64 and #ids == 64,
			"invalid cloud parity record: " .. line
		)
		proofs[path] =
			{ source = source, ids = ids, seconds = assert(tonumber(seconds)), bytes = assert(tonumber(bytes)) }
	end
	return proofs
end

function Plan.select(proofs: Registry, producers: { Gate.ProducerDraft }, journeys: { Journey }): { Group }
	local groups: { Group } = {}
	for _, producer in producers do
		local paths = producer.locators
		if
			producer.kind == "tests"
			and paths
			and #paths == 1
			and not producer.cases
			and #(producer.requires or {}) == 0
			and #(producer.silent or {}) == 0
		then
			local path = paths[1]
			local proof = proofs[path]
			if proof and proof.source == Plan.source(path, nil) then
				table.insert(groups, { id = producer.id, paths = paths, proof = proof })
			end
		end
	end
	for _, row in journeys do
		local proof = proofs[row.path]
		if
			proof
			and not row.fixture
			and (not row.cases or #row.cases > 0)
			and proof.source == Plan.source(row.spec, row.path)
		then
			table.insert(
				groups,
				{ id = hash(row.path), paths = { row.spec }, journey = row.path, cases = row.cases, proof = proof }
			)
		end
	end
	return groups
end

function Plan.coalesce(groups: { Group }): ({ Group }, { [string]: { Group } })
	local specs: { [string]: string } = {}
	local seen: { [string]: boolean } = {}
	for _, group in groups do
		assert(not seen[group.id], "duplicate group id")
		seen[group.id] = true
		if not group.journey then
			assert(not specs[group.paths[1]], "duplicate whole spec")
			specs[group.paths[1]] = group.id
		end
	end
	local pending: { Group } = {}
	local covered: { [string]: { Group } } = {}
	for _, group in groups do
		local owner = group.journey and specs[group.paths[1]]
		if owner then
			local selectors = covered[owner] or {}
			table.insert(selectors, group)
			covered[owner] = selectors
		else
			table.insert(pending, group)
		end
	end
	return pending, covered
end

function Plan.selector(report: Core.Report, group: Group): Core.Report?
	if not group.journey or report.total ~= report.passed then
		return nil
	end
	local spec = group.paths[1]
	local prefix = spec .. "::"
	local selected = Core.merge({}, report.executor, report.environment)
	selected.capabilities = report.capabilities
	selected.sources = report.sources
	local byId: { [string]: Core.CaseResult } = {}
	for _, row in report.results do
		if row.source ~= spec or row.id:sub(1, #prefix) ~= prefix or row.status ~= "passed" then
			return nil
		end
		local result = table.clone(row)
		result.source = nil
		result.id = row.id:sub(#prefix + 1)
		if byId[result.id] then
			return nil
		end
		byId[result.id] = result
		if not group.cases then
			table.insert(selected.results, result)
		end
	end
	for _, id in group.cases or {} do
		if not byId[id] then
			return nil
		end
		table.insert(selected.results, byId[id])
	end
	for _, row in selected.results do
		selected.durationMicros += row.durationMicros
	end
	selected.total = #selected.results
	selected.passed = selected.total
	return if selected.total > 0 and Plan.signature(selected, false) == group.proof.ids then selected else nil
end

local function estimate(groups: { Group }, limits: Limits): number
	local total = 0
	for _, group in groups do
		total += group.proof.seconds + (limits.overhead or 0)
	end
	return total
end

local function pack(groups: { Group }, commit: string, limits: Limits, taper: boolean): { Batch }
	local ordered = table.clone(groups)
	table.sort(ordered, function(a: Group, b: Group)
		return if a.proof.seconds == b.proof.seconds then a.id < b.id else a.proof.seconds > b.proof.seconds
	end)
	local batches: { Batch } = {}
	local seconds: { number } = {}
	local bytes: { number } = {}
	local fixtures = limits.fixtures
	local secondsNeeded = estimate(groups, limits)
	local parallel = if secondsNeeded <= (limits.serialSeconds or 0) then 1 else limits.parallel or 1
	for _, group in ordered do
		local at = #batches + 1
		local duration = group.proof.seconds + (limits.overhead or 0)
		local size = group.proof.bytes
		assert(
			duration <= (limits.singleSeconds or limits.seconds) and size <= limits.bytes,
			"oversize cloud group " .. group.id
		)
		if #batches >= parallel then
			for index, batch in batches do
				local limit = if taper and index > lastWindow(limits)
					then limits.seconds - window(limits)
					else limits.seconds
				if
					#batch.groups < fixtures
					and seconds[index] + duration <= limit
					and bytes[index] + size <= limits.bytes
					and (
						at > #batches
						or (if parallel == 1 then seconds[index] > seconds[at] else seconds[index] < seconds[at])
					)
				then
					at = index
				end
			end
		end
		if not batches[at] then
			batches[at] = { commit = commit, groups = {} }
			seconds[at], bytes[at] = 0, 0
		end
		table.insert(batches[at].groups, group)
		seconds[at] += duration
		bytes[at] += size
	end
	return batches
end

function Plan.pack(groups: { Group }, commit: string, limits: Limits): { Batch }
	validate(groups, commit, limits)
	local total = estimate(groups, limits)
	local taper = limits.windows ~= nil and total > lastWindow(limits) * limits.seconds and total <= target(limits)
	local batches = pack(groups, commit, limits, taper)
	if taper and #batches > capacity(limits) then
		return pack(groups, commit, limits, false)
	end
	return batches
end

type Candidate = { id: string, cost: number, ratio: number }

function Plan.balance(
	groups: { Group },
	seconds: { [string]: number },
	slots: number,
	limits: Limits,
	budgetSeconds: number
): { Group }
	assert(limits.windows and slots >= 0 and budgetSeconds >= 0, "expected a window and local budget")
	local pending, covered = Plan.coalesce(groups)
	local tasks = #Plan.pack(pending, "estimate", limits)
	if tasks < capacity(limits) or (tasks == capacity(limits) and estimate(pending, limits) <= target(limits)) then
		return groups
	end
	local candidates: { Candidate } = {}
	for _, group in pending do
		local localTime = seconds[group.paths[1]]
		if group.journey or covered[group.id] or not localTime or localTime <= 0 then
			continue
		end
		local cost = localTime
		if group.proof.seconds > 0 and cost <= group.proof.seconds + window(limits) then
			table.insert(candidates, { id = group.id, cost = cost, ratio = group.proof.seconds / cost })
		end
	end
	table.sort(candidates, function(a: Candidate, b: Candidate)
		return if a.ratio == b.ratio then a.id < b.id else a.ratio > b.ratio
	end)
	local budget = slots * budgetSeconds
	local excluded: { [string]: boolean } = {}
	local best = groups
	local windows = math.ceil(tasks / starts(limits))
	for _, item in candidates do
		if item.cost > budget then
			continue
		end
		budget -= item.cost
		excluded[item.id] = true
		local rest: { Group } = {}
		for _, group in pending do
			if not excluded[group.id] then
				table.insert(rest, group)
			end
		end
		local needed = math.ceil(#Plan.pack(rest, "estimate", limits) / starts(limits))
		local fits = needed * starts(limits) <= capacity(limits) and estimate(rest, limits) <= target(limits)
		if needed < windows or fits then
			windows = needed
			best = {}
			for _, group in groups do
				if not excluded[group.id] then
					table.insert(best, group)
				end
			end
			if fits then
				break
			end
		end
	end
	return best
end

function Plan.split(report: Core.Report, count: number): { Core.Report }
	local parts: { Core.Report } = {}
	for i = 1, count do
		local part = Core.merge({}, report.executor, report.environment)
		part.sources = report.sources
		part.capabilities = report.capabilities
		parts[i] = part
	end
	for _, result in report.results do
		local prefix, id = result.id:match "^(%d+)/(.+)$"
		local index = assert(tonumber(prefix), "unbound cloud case")
		assert(tostring(index) == prefix, "invalid cloud group index")
		local part = assert(parts[index], "foreign cloud group")
		local row = table.clone(result)
		row.id = assert(id)
		table.insert(part.results, row)
		part.total += 1
		part.durationMicros += row.durationMicros
		if row.status == "passed" then
			part.passed += 1
		elseif row.status == "failed" then
			part.failed += 1
		elseif row.status == "skipped" then
			part.skipped += 1
		elseif row.status == "unsupported" then
			part.unsupported += 1
		elseif row.status == "cancelled" then
			part.cancelled += 1
		else
			part.timedOut += 1
		end
	end
	return parts
end

return Plan
