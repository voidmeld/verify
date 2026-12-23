--!strict

local Text = require "../core/format"
local GateTypes = require "./gate-types"

local function format(outcome: GateTypes.Outcome): string
	local lines: { string } = {
		`gate {outcome.gate} run {outcome.runId} [{outcome.digest}]`,
		"scope: " .. outcome.scope.label,
	}
	local add = Text.append(lines)
	for _, record in outcome.producers do
		local tag = if record.reused and record.pulledByDependency
			then " [reused,dependency]"
			elseif record.reused then " [reused]"
			elseif record.pulledByDependency then " [dependency]"
			else ""
		add(
			"  %-12s %s (%s)%s%s",
			record.status,
			record.id,
			record.kind,
			tag,
			if record.status == "not_selected" then "" else (" %.2fs"):format(record.durationMicros / 1e6)
		)
		if record.status ~= "passed" and record.status ~= "not_selected" and record.detail ~= nil then
			add("      " .. record.detail)
		end
	end
	local acc = outcome.acceptance
	add(`verdict: {acc.verdict}{if acc.releasable then " (releasable)" else ""}`)
	if acc.verdict ~= "release" then
		for _, reason in acc.reasons do
			add("  " .. reason)
		end
	end
	if #acc.skippedByTier > 0 then
		add(`skipped by tier ({#acc.skippedByTier}): {table.concat(acc.skippedByTier, ", ")}`)
	end
	if #acc.deselected > 0 then
		add(`deselected cases ({#acc.deselected}): {table.concat(acc.deselected, ", ")}`)
	end
	return table.concat(lines, "\n")
end

local function explain(outcome: GateTypes.Outcome, id: string): string?
	local lines: { string } = {}
	local add = Text.append(lines)
	local function addOpt(prefix: string, value: string?)
		if value ~= nil then
			add(prefix .. value)
		end
	end
	for _, record in outcome.producers do
		if record.id == id then
			add(
				`producer {record.id} ({record.kind}{if record.tier ~= nil then ", tier " .. record.tier else ""}): {record.status}`
			)
			addOpt("  why it exists: ", record.why)
			add(
				if not record.selected
					then "  " .. (record.detail or "not selected")
					elseif record.pulledByDependency then "  selected because a selected producer runs after it"
					else "  selected by this run: " .. outcome.scope.label
			)
			if record.selected then
				addOpt("  ", record.detail)
			end
			addOpt("  deferred: ", record.deferral)
			addOpt("  blocked by ", record.blockedBy)
			if record.reused then
				add("  reused from " .. tostring(record.reuseReference))
			end
			add(`  {#record.caseIds} case(s) reported, {#record.deselected} deselected`)
			addOpt("  log: ", if record.log ~= nil then record.log.reference else nil)
			return table.concat(lines, "\n")
		end
	end
	for _, result in outcome.execution.report.results do
		if result.id == id then
			add(`case {result.id}{if result.source ~= nil then ` [{result.source}]` else ""}: {result.status}`)
			for _, record in outcome.producers do
				if table.find(record.caseIds, id) ~= nil and record.id ~= id then
					add(`  adopted by producer {record.id} ({record.status})`)
				end
			end
			addOpt("  skipped: ", result.skipReason)
			for _, failure in result.failures do
				add(`  {failure.phase} {failure.outcome}: {failure.message}`)
			end
			if #result.missingCapabilities > 0 then
				add("  missing: " .. table.concat(result.missingCapabilities, ", "))
			end
			return table.concat(lines, "\n")
		end
	end
	return nil
end

local function list(gate: GateTypes.Gate): string
	local lines: { string } = {}
	local add = Text.append(lines)
	for _, producer in gate.producers do
		add(
			"%-14s %-9s %-8s%s%s",
			producer.id,
			producer.kind,
			producer.tier or "-",
			if #producer.after > 0 then " after " .. table.concat(producer.after, ",") else "",
			if producer.why ~= nil then "  " .. producer.why else ""
		)
	end
	return table.concat(lines, "\n")
end

return { format = format, explain = explain, list = list }
