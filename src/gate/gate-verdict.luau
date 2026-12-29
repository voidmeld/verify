--!strict

local Types = require "../core/types"
local GateJob = require "./gate-job"
local GateSelect = require "./gate-select"
local GateTypes = require "./gate-types"

type ProducerRecord = GateTypes.ProducerRecord
type Gate = GateTypes.Gate

local listed, toSet = GateSelect.listed, GateJob.toSet

local function cloneList(v: { string }?): { string }
	return if v ~= nil then table.clone(v) else {}
end

local function accept(
	exec: Types.ExecutionReport,
	recs: { ProducerRecord },
	scope: GateTypes.Scope,
	missing: { string }
): GateTypes.Acceptance
	local passed: { string }, failed: { string }, deferred: { string }, reused: { string }, notSel: { string }, reasons: { string } =
		{}, {}, {}, {}, {}, {}
	for _, r in recs do
		if r.reused then
			table.insert(reused, r.id)
		end
		if r.status == "not_selected" then
			table.insert(notSel, r.id)
		elseif r.status == "passed" then
			table.insert(passed, r.id)
		elseif r.status == "deferred" then
			table.insert(deferred, r.id)
			table.insert(reasons, `{r.id} deferred: {r.deferral or r.detail}`)
		else
			table.insert(failed, r.id)
			table.insert(reasons, `{r.id} {r.status}{if r.detail ~= nil then ": " .. r.detail else ""}`)
		end
	end
	local unacc = false
	local function fail(msg: string)
		unacc = true
		table.insert(reasons, msg)
	end
	if #missing > 0 then
		fail("selected case(s) were not found in any selected producer: " .. table.concat(missing, ", "))
	end
	for _, f in exec.facts do
		if f.severity == "failure" then
			fail(`{f.code}: {f.detail}`)
		end
	end
	local rep = exec.report
	if rep.total == 0 then
		fail "the gate ran no case"
	end
	if rep.failed + rep.timedOut + rep.cancelled > 0 and #failed == 0 then
		fail "the report holds failing cases that no producer record accounts for"
	end
	if #failed == 0 and #deferred == 0 and rep.passed + #scope.deselected ~= rep.total then
		fail "the report holds cases that did not pass although every producer record passed"
	end
	local verdict: GateTypes.Verdict = if #failed > 0 or unacc
		then "failed"
		elseif not scope.complete then "selected"
		elseif #deferred > 0 then "deferred"
		else "release"
	if verdict == "selected" then
		local desel = if #scope.deselected > 0 then ` and {#scope.deselected} case(s) were deselected` else ""
		table.insert(
			reasons,
			`{#passed + #deferred} of {#recs} producer(s) were selected{desel}; this is not the complete gate`
		)
	end
	return {
		verdict = verdict,
		releasable = verdict == "release",
		complete = scope.complete,
		reasons = reasons,
		passed = passed,
		failed = failed,
		deferred = deferred,
		reused = reused,
		notSelected = notSel,
		skippedByTier = scope.skippedByTier,
		deselected = scope.deselected,
	}
end

local function missingCases(recs: { ProducerRecord }, req: GateTypes.Selection): { string }
	local found: { [string]: boolean }, ran = {}, false
	for _, r in recs do
		local skip, pre = toSet(r.deselected), r.id .. ":"
		for _, id in r.caseIds do
			if not skip[id] and id ~= r.id then
				if r.kind == "tests" and r.status ~= "not_selected" then
					ran = true
				end
				found[id] = true
				if string.sub(id, 1, #pre) == pre then
					found[string.sub(id, #pre + 1)] = true
				end
			end
		end
	end
	local missing: { string } = {}
	for _, id in listed(req.cases) do
		if not found[id] then
			table.insert(missing, id)
		end
	end
	local srcs = listed(req.sources)
	if (req.nameContains ~= nil or #srcs > 0) and not ran then
		local parts: { string } = {}
		if req.nameContains ~= nil then
			table.insert(parts, ("name %q"):format(req.nameContains))
		end
		if #srcs > 0 then
			table.insert(parts, "source " .. table.concat(srcs, ","))
		end
		table.insert(missing, table.concat(parts, " "))
	end
	return missing
end

local function scopeOf(
	gate: Gate,
	exec: Types.ExecutionReport,
	recs: { ProducerRecord },
	res: GateSelect.Resolved,
	req: GateTypes.Selection
): GateTypes.Scope
	local sel: { string }, notSel: { string }, byTier: { string }, desel: { string } = {}, {}, {}, {}
	for _, r in recs do
		if r.status == "not_selected" then
			table.insert(notSel, r.id)
			if res.byTier[r.id] then
				table.insert(byTier, r.id)
			end
		else
			table.insert(sel, r.id)
		end
		for _, id in r.deselected do
			table.insert(desel, id)
		end
	end
	local complete, label = exec.provenance.complete and #desel == 0, "complete"
	if not complete then
		local parts: { string } = {}
		local function addList(pre: string, vals: { string }?)
			if vals ~= nil and #vals > 0 then
				table.insert(parts, pre .. table.concat(vals, ","))
			end
		end
		addList("tier ", req.tiers)
		addList("ids ", req.ids)
		addList("tags ", req.tags)
		addList("cases ", req.cases)
		if req.nameContains ~= nil then
			table.insert(parts, ("name %q"):format(req.nameContains))
		end
		addList("source ", req.sources)
		local p = if #parts > 0 then table.concat(parts, "; ") else "run"
		label =
			`selected {p}: {#sel} of {#gate.producers} producers, {#notSel} not selected ({#byTier} by tier), {#desel} case(s) deselected`
	end
	return {
		complete = complete,
		label = label,
		ids = cloneList(req.ids),
		tiers = cloneList(req.tiers),
		tags = cloneList(req.tags),
		cases = cloneList(req.cases),
		nameContains = req.nameContains,
		sources = cloneList(req.sources),
		selected = sel,
		notSelected = notSel,
		skippedByTier = byTier,
		deselected = desel,
	}
end

return { accept = accept, missingCases = missingCases, scopeOf = scopeOf }
