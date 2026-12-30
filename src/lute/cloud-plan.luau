--!strict

local Core = require "../core"
local Report = require "../core/report"
local Gate = require "../gate"
local hash = require "./hash"
local Wire = require "./wire"
local fs = require "@std/fs"

local Plan = {}
export type Proof = { source: string, ids: string, seconds: number, bytes: number }
export type Registry = { [string]: Proof }
export type Group = { id: string, paths: { string }, journey: string?, cases: { string }?, proof: Proof }
export type Batch = { commit: string, groups: { Group } }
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
type Selector = { id: string, paths: { string }, journey: string?, cases: { string }? }
export type Candidate = Selector & { source: string, previous: Proof? }
export type Audit = {
	matched: { Group },
	stale: { Candidate },
	unenrolled: { Candidate },
	orphaned: { string },
}
export type Timing = { seconds: number, bytes: number }
export type Timings = { [string]: Timing }
export type Portability = { portable: { string }, hostOnly: { [string]: string } }
type Move = { id: string, cost: number, ratio: number }

local function natural(v: number): boolean
	return v > 0 and v < math.huge and v % 1 == 0
end
Plan.natural = natural

local function windowMetrics(l: Limits): (number, number, number, number)
	local s, w = l.starts or 1, l.windowSeconds or 0
	local cap = s * (l.windows or 1)
	return s, w, cap, cap * l.seconds - s * w
end

function Plan.source(path: string, journey: string?): string
	return hash(fs.readFileToString(path) .. (if journey then "\0" .. fs.readFileToString(journey) else ""))
end

function Plan.signature(report: Core.Report, verdicts: boolean): string
	local ids: { string } = table.create<<string>>(#report.results)
	for i, row in report.results do
		ids[i] = Wire.encode { row.source or "", row.id, if verdicts then row.status else "" }
	end
	table.sort(ids)
	return hash(table.concat(ids, "\n"))
end

local function validate(groups: { Group }, commit: string, limits: Limits)
	local single = limits.singleSeconds or limits.seconds
	assert(
		commit ~= "" and natural(limits.bytes) and natural(limits.fixtures) and natural(limits.parallel or 1),
		"invalid cloud limits"
	)
	assert(
		limits.seconds > 0
			and limits.seconds < math.huge
			and (limits.overhead or 0) >= 0
			and single >= limits.seconds
			and single < math.huge,
		"invalid cloud duration"
	)
	if limits.windows then
		local s, w = limits.starts or 1, limits.windowSeconds or 0
		assert(natural(limits.windows) and natural(s) and w > 0 and w < limits.seconds, "invalid start windows")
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

local function eligible(producers: { Gate.ProducerDraft }, journeys: { Journey }): { Selector }
	local items: { Selector } = {}
	for _, p in producers do
		local paths = p.locators
		local whole = p.kind == "tests" and not p.cases and #(p.requires or {}) == 0 and #(p.silent or {}) == 0
		if whole and paths and #paths == 1 then
			items[#items + 1] = { id = p.id, paths = paths }
		end
	end
	for _, row in journeys do
		if not row.fixture and (not row.cases or #row.cases > 0) then
			items[#items + 1] = { id = hash(row.path), paths = { row.spec }, journey = row.path, cases = row.cases }
		end
	end
	return items
end
Plan.eligible = eligible

local function admit(item: Selector, proof: Proof): Group
	return { id = item.id, paths = item.paths, journey = item.journey, cases = item.cases, proof = proof }
end

function Plan.select(proofs: Registry, producers: { Gate.ProducerDraft }, journeys: { Journey }): { Group }
	local groups: { Group } = {}
	for _, item in eligible(producers, journeys) do
		local proof = proofs[item.journey or item.paths[1]]
		if proof and proof.source == Plan.source(item.paths[1], item.journey) then
			groups[#groups + 1] = admit(item, proof)
		end
	end
	return groups
end

function Plan.audit(proofs: Registry, producers: { Gate.ProducerDraft }, journeys: { Journey }): Audit
	local result: Audit = { matched = {}, stale = {}, unenrolled = {}, orphaned = {} }
	local live: { [string]: boolean } = {}
	for _, item in eligible(producers, journeys) do
		local name = item.journey or item.paths[1]
		local source, proof = Plan.source(item.paths[1], item.journey), proofs[name]
		live[name] = true
		if proof and proof.source == source then
			table.insert(result.matched, admit(item, proof))
		else
			table.insert(if proof then result.stale else result.unenrolled, {
				id = item.id,
				paths = item.paths,
				journey = item.journey,
				cases = item.cases,
				source = source,
				previous = proof,
			})
		end
	end
	result.orphaned = Plan.prune(table.clone(proofs), live)
	return result
end

function Plan.prune(registry: Registry, live: { [string]: boolean }): { string }
	local removed: { string } = {}
	for name in registry do
		if not live[name] then
			removed[#removed + 1] = name
		end
	end
	for _, name in removed do
		registry[name] = nil
	end
	table.sort(removed)
	return removed
end

function Plan.coalesce(groups: { Group }): ({ Group }, { [string]: { Group } })
	local specs: { [string]: string } = {}
	local seen: { [string]: boolean } = {}
	for _, g in groups do
		assert(not seen[g.id], "duplicate group id")
		seen[g.id] = true
		if not g.journey then
			assert(not specs[g.paths[1]], "duplicate whole spec")
			specs[g.paths[1]] = g.id
		end
	end
	local pending: { Group } = {}
	local covered: { [string]: { Group } } = {}
	for _, g in groups do
		local owner = g.journey and specs[g.paths[1]]
		if owner then
			local list = covered[owner]
			if not list then
				list = {}
				covered[owner] = list
			end
			list[#list + 1] = g
		else
			pending[#pending + 1] = g
		end
	end
	return pending, covered
end

local function rebuild(report: Core.Report, rows: { Core.CaseResult }): Core.Report
	local micros = 0
	for _, row in rows do
		micros += row.durationMicros
	end
	local environment = table.clone(report.environment)
	return Report.build(report.executor, environment, report.capabilities, report.sources, rows, micros)
end

function Plan.selector(report: Core.Report, group: Group): Core.Report?
	if not group.journey or report.total ~= report.passed then
		return nil
	end
	local spec = group.paths[1]
	local prefix = spec .. "::"
	local byId: { [string]: Core.CaseResult } = {}
	local results: { Core.CaseResult } = {}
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
			results[#results + 1] = result
		end
	end
	if group.cases then
		for _, id in group.cases do
			local row = byId[id]
			if not row then
				return nil
			end
			results[#results + 1] = row
		end
	end
	local selected = rebuild(report, results)
	return if selected.total > 0 and Plan.signature(selected, false) == group.proof.ids then selected else nil
end

local function estimate(groups: { Group }, overhead: number): number
	local total = 0
	for _, group in groups do
		total += group.proof.seconds + overhead
	end
	return total
end

local function pack(groups: { Group }, commit: string, limits: Limits, taper: boolean): { Batch }
	local ordered = table.clone(groups)
	table.sort(ordered, function(a: Group, b: Group)
		return if a.proof.seconds == b.proof.seconds then a.id < b.id else a.proof.seconds > b.proof.seconds
	end)
	local overhead = limits.overhead or 0
	local single = limits.singleSeconds or limits.seconds
	local s, w, cap = windowMetrics(limits)
	local lastWin = cap - s
	local parallel = if estimate(groups, overhead) <= (limits.serialSeconds or 0) then 1 else limits.parallel or 1
	local batches: { Batch } = {}
	local seconds: { number } = {}
	local bytes: { number } = {}
	for _, group in ordered do
		local at = #batches + 1
		local duration, size = group.proof.seconds + overhead, group.proof.bytes
		assert(duration <= single and size <= limits.bytes, "oversize cloud group " .. group.id)
		if #batches >= parallel then
			for index, batch in batches do
				local limit = if taper and index > lastWin then limits.seconds - w else limits.seconds
				if
					#batch.groups < limits.fixtures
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
		local list = batches[at].groups
		list[#list + 1] = group
		seconds[at] += duration
		bytes[at] += size
	end
	return batches
end

function Plan.pack(groups: { Group }, commit: string, limits: Limits): { Batch }
	validate(groups, commit, limits)
	local s, _, cap, tgt = windowMetrics(limits)
	local total = estimate(groups, limits.overhead or 0)
	local taper = limits.windows ~= nil and total > (cap - s) * limits.seconds and total <= tgt
	local batches = pack(groups, commit, limits, taper)
	return if taper and #batches > cap then pack(groups, commit, limits, false) else batches
end

local function without(list: { Group }, excluded: { [string]: boolean }): { Group }
	local out: { Group } = {}
	for _, g in list do
		if not excluded[g.id] then
			out[#out + 1] = g
		end
	end
	return out
end

function Plan.balance(
	groups: { Group },
	seconds: { [string]: number },
	slots: number,
	limits: Limits,
	budgetSeconds: number
): { Group }
	assert(limits.windows and slots >= 0 and budgetSeconds >= 0, "expected a window and local budget")
	local pending, covered = Plan.coalesce(groups)
	local s, w, cap, tgt = windowMetrics(limits)
	local overhead = limits.overhead or 0
	local tasks = #Plan.pack(pending, "estimate", limits)
	if tasks < cap or (tasks == cap and estimate(pending, overhead) <= tgt) then
		return groups
	end
	local candidates: { Move } = {}
	for _, group in pending do
		local cost = seconds[group.paths[1]]
		if
			not group.journey
			and not covered[group.id]
			and cost
			and cost > 0
			and group.proof.seconds > 0
			and cost <= group.proof.seconds + w
		then
			candidates[#candidates + 1] = { id = group.id, cost = cost, ratio = group.proof.seconds / cost }
		end
	end
	table.sort(candidates, function(a: Move, b: Move)
		return if a.ratio == b.ratio then a.id < b.id else a.ratio > b.ratio
	end)
	local budget = slots * budgetSeconds
	local excluded: { [string]: boolean } = {}
	local best = groups
	local windows = math.ceil(tasks / s)
	for _, item in candidates do
		if item.cost > budget then
			continue
		end
		budget -= item.cost
		excluded[item.id] = true
		local rest = without(pending, excluded)
		local needed = math.ceil(#Plan.pack(rest, "estimate", limits) / s)
		local fits = needed * s <= cap and estimate(rest, overhead) <= tgt
		if needed < windows or fits then
			windows = needed
			best = without(groups, excluded)
			if fits then
				break
			end
		end
	end
	return best
end

function Plan.split(report: Core.Report, count: number): { Core.Report }
	local rows: { { Core.CaseResult } } = {}
	for i = 1, count do
		rows[i] = {}
	end
	for _, result in report.results do
		local prefix, id = result.id:match "^(%d+)/(.+)$"
		local index = assert(tonumber(prefix), "unbound cloud case")
		assert(tostring(index) == prefix, "invalid cloud group index")
		local part = assert(rows[index], "foreign cloud group")
		local row = table.clone(result)
		row.id = assert(id)
		part[#part + 1] = row
	end
	local parts: { Core.Report } = {}
	for i, part in rows do
		parts[i] = rebuild(report, part)
	end
	return parts
end

return Plan
