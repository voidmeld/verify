--!strict
local Capability = require "./capability"
local Types = require "./types"
local Shape = require "./shape"

type Plan = Types.Plan
type PlanDraft = Types.PlanDraft
type PlanPolicy = Types.PlanPolicy
type PlanUnit = Types.PlanUnit
type PlanBatch = Types.PlanBatch
type RetryPolicy = Types.RetryPolicy

local SCHEMA_VERSION = 1
local RETRYABLE: { [string]: boolean } = { faulted = true, timed_out = true }
local EMPTY_POLICY: Types.PlanPolicyDraft = {}
local ensure = Shape.ensure

local function normalizeRetry(retry: RetryPolicy?, label: string): RetryPolicy
	if retry == nil then
		return { maxAttempts = 1, on = { "faulted" } }
	end
	local outcomes = Capability.sorted(retry.on, label .. ".on")
	for _, out in outcomes do
		ensure(
			RETRYABLE[out],
			("%s.on names %q, which is not an infrastructure outcome; only faulted and timed_out may be retried"):format(
				label,
				out
			),
			3
		)
	end
	local maxAttempts = Shape.positiveInteger(retry.maxAttempts, 1, label .. ".maxAttempts")
	ensure(
		maxAttempts == 1 or #outcomes > 0,
		label .. " allows more than one attempt but names no retryable outcome",
		3
	)
	return { maxAttempts = maxAttempts, on = outcomes }
end
local function normalizePolicy(policy: (Types.PlanPolicyDraft | PlanPolicy)?, label: string): PlanPolicy
	local src: Types.PlanPolicyDraft | PlanPolicy = if policy ~= nil then policy else EMPTY_POLICY
	local st = src.caseIdStyle
	local style: "unit-prefixed" | "bare" = if st == "bare"
		then "bare"
		elseif st == nil or st == "unit-prefixed" then "unit-prefixed"
		else error(label .. ".caseIdStyle must be unit-prefixed or bare", 3)
	return {
		failFast = src.failFast == true,
		maxParallelBatches = Shape.positiveInteger(src.maxParallelBatches, 1, label .. ".maxParallelBatches"),
		batchCount = if src.batchCount ~= nil
			then Shape.positiveInteger(src.batchCount, 1, label .. ".batchCount")
			else nil,
		deadlineSeconds = Shape.positiveFinite(src.deadlineSeconds, label .. ".deadlineSeconds"),
		runDeadlineSeconds = Shape.positiveFinite(src.runDeadlineSeconds, label .. ".runDeadlineSeconds"),
		retry = normalizeRetry(src.retry, label .. ".retry"),
		caseIdStyle = style,
	}
end
local function validate(draft: PlanDraft | Plan): Plan
	ensure(
		draft.schemaVersion == nil or draft.schemaVersion == SCHEMA_VERSION,
		("unsupported execution plan schema major %s; expected %d"):format(
			tostring(draft.schemaVersion),
			SCHEMA_VERSION
		)
	)
	ensure(type(draft.id) == "string" and draft.id ~= "", "execution plan id must be a non-empty string")
	local ids: { [string]: boolean }, locs: { [string]: boolean }, units: { PlanUnit } = {}, {}, {}
	for i, u in draft.units do
		ensure(type(i) == "number" and i == #units + 1, "execution plan units must be a dense array")
		ensure(type(u.id) == "string" and u.id ~= "", ("execution plan unit %d has an empty id"):format(i))
		ensure(
			type(u.locator) == "string" and u.locator ~= "",
			("execution plan unit %q has an empty locator"):format(u.id)
		)
		ensure(u.group ~= "", ("execution plan unit %q has an empty group"):format(u.id))
		ensure(not ids[u.id], "duplicate execution plan unit id: " .. u.id)
		ensure(not locs[u.locator], "duplicate execution plan unit locator: " .. u.locator)
		ensure(
			u.weight == nil or (type(u.weight) == "number" and u.weight > 0 and u.weight < math.huge),
			("execution plan unit %q weight must be a positive finite number"):format(u.id)
		)
		ids[u.id], locs[u.locator] = true, true
		units[#units + 1] = {
			id = u.id,
			locator = u.locator,
			group = u.group,
			weight = u.weight or 1,
			tags = Capability.sorted(u.tags, ("execution plan unit %q tags"):format(u.id)),
			requires = Capability.sorted(u.requires, ("execution plan unit %q requirements"):format(u.id)),
			deadlineSeconds = Shape.positiveFinite(
				u.deadlineSeconds,
				("execution plan unit %q deadlineSeconds"):format(u.id)
			),
		}
	end
	return {
		schemaVersion = SCHEMA_VERSION,
		id = draft.id,
		requires = Capability.sorted(draft.requires, "execution plan requirements"),
		policy = normalizePolicy(draft.policy, "execution plan policy"),
		units = units,
	}
end
local function select(plan: PlanDraft | Plan, sel: Types.PlanSelection?): Plan
	local checked = validate(plan)
	if sel == nil then
		return checked
	end
	local ids, tags = Capability.set(sel.ids), Capability.set(sel.tags)
	local caps, grps = Capability.set(sel.capabilities), Capability.set(sel.groups)
	local hasIds, hasTags, hasCaps, hasGrps = next(ids) ~= nil, next(tags) ~= nil, next(caps) ~= nil, next(grps) ~= nil
	local pred, units: { PlanUnit } = sel.predicate, {}
	for _, u in checked.units do
		if
			(not hasIds or ids[u.id])
			and (not hasTags or Capability.intersects(u.tags, tags))
			and (not hasCaps or Capability.intersects(u.requires, caps))
			and (not hasGrps or (u.group ~= nil and grps[u.group]))
			and (
				pred == nil
				or pred { id = u.id, source = u.locator, path = {}, name = u.id, tags = u.tags, requires = u.requires }
			)
		then
			units[#units + 1] = u
		end
	end
	return {
		schemaVersion = SCHEMA_VERSION,
		id = checked.id,
		requires = checked.requires,
		policy = checked.policy,
		units = units,
	}
end
local function partition(plan: PlanDraft | Plan, batchCount: number, mode: Types.BatchingMode?): { PlanBatch }
	local checked = validate(plan)
	ensure(batchCount >= 1 and batchCount % 1 == 0, "execution plan batch count must be a positive integer")
	ensure(
		mode == nil or mode == "count" or mode == "weighted",
		"execution plan batching mode must be count or weighted"
	)
	local weighted = mode == "weighted"
	type Group = { key: string, first: string, size: number }
	local groups: { Group }, byKey: { [string]: Group } = {}, {}
	for _, u in checked.units do
		local k = if u.group ~= nil then "g:" .. u.group else "u:" .. u.id
		local g = byKey[k]
		if g == nil then
			g = { key = k, first = u.id, size = 0 }
			byKey[k], groups[#groups + 1] = g, g
		end
		g.size += if weighted then u.weight else 1
	end
	table.sort(groups, function(a: Group, b: Group)
		return if a.size ~= b.size then a.size > b.size else a.first < b.first
	end)
	local assign: { [string]: number }, sizes: { number } = {}, table.create(batchCount, 0)
	for _, g in groups do
		local target = 1
		for c = 2, batchCount do
			if sizes[c] < sizes[target] then
				target = c
			end
		end
		assign[g.key], sizes[target] = target, sizes[target] + g.size
	end
	local batches: { PlanBatch } = {}
	for i = 1, batchCount do
		batches[i] =
			{ id = ("batch-%d"):format(i), index = i, units = {}, deadlineSeconds = checked.policy.deadlineSeconds }
	end
	for _, u in checked.units do
		local k = if u.group ~= nil then "g:" .. u.group else "u:" .. u.id
		local bu = batches[assign[k]].units
		bu[#bu + 1] = u
	end
	return batches
end
local function caseId(unitId: string, path: { string }, name: string, style: string?): string
	ensure(unitId ~= "" and name ~= "", "a case id needs a non-empty unit id and case name")
	local tail = if #path == 0 then name else table.concat(path, " > ") .. " > " .. name
	if style == nil or style == "unit-prefixed" then
		return unitId .. "::" .. tail
	elseif style == "bare" then
		return tail
	end
	error("unknown case id style: " .. tostring(style), 2)
end
local function digest(plan: PlanDraft | Plan): string
	local c = validate(plan)
	local p = c.policy
	local pieces: { string } = {
		("v%d"):format(c.schemaVersion),
		c.id,
		table.concat(c.requires, ","),
		"failFast=" .. tostring(p.failFast),
		("parallel=%d"):format(p.maxParallelBatches),
		"batches=" .. tostring(p.batchCount),
		"deadline=" .. tostring(p.deadlineSeconds),
		"runDeadline=" .. tostring(p.runDeadlineSeconds),
		("attempts=%d"):format(p.retry.maxAttempts),
		"retryOn=" .. table.concat(p.retry.on, ","),
		"ids=" .. p.caseIdStyle,
	}
	for _, u in c.units do
		pieces[#pieces + 1] = ("%s|%s|%s|%s|%s|%s|%s"):format(
			u.id,
			u.locator,
			tostring(u.group),
			table.concat(u.tags, ","),
			table.concat(u.requires, ","),
			tostring(u.deadlineSeconds),
			tostring(u.weight)
		)
	end
	return Shape.fingerprint(table.concat(pieces, "\n"))
end
return {
	SCHEMA_VERSION = SCHEMA_VERSION,
	validate = validate,
	select = select,
	partition = partition,
	caseId = caseId,
	digest = digest,
}
