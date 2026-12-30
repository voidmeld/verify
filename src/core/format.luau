--!strict
local Performance = require "./performance"
local Shape = require "./shape"
local Types = require "./types"

local function append(lines: { string }): (string, ...unknown) -> ()
	return function(t: string, ...: unknown)
		lines[#lines + 1] = if select("#", ...) == 0 then t else string.format(t, ...)
	end
end
local function num(v: number?): string
	return if v == nil then "-" else ("%.4g"):format(v)
end
local function measurementLine(m: Types.Measurement): string
	local s = m.evaluation.summary
	local parts = { ("%s [%s] n=%d"):format(m.name, s.unit, s.sampleCount), "p50=" .. num(s.p50), "p95=" .. num(s.p95) }
	local extra: { Performance.PercentileValue } = s.percentiles or {}
	for _, e in extra do
		parts[#parts + 1] = ("p%s=%s"):format(num(e.percentile), num(e.value))
	end
	parts[#parts + 1] = m.evaluation.reason
	return table.concat(parts, " ")
end
local function counts(r: Types.Report): (number, number, number, number, number, number, number)
	return r.passed, r.failed, r.skipped, r.unsupported, r.timedOut, r.cancelled, r.total
end
local function format(rep: Types.Report): string
	local lines = { ("Verify receipt v%d — %s"):format(rep.schemaVersion, rep.executor) }
	local add = append(lines)
	for _, k in Shape.sortedKeys(rep.environment) do
		add("  %s: %s", k, rep.environment[k])
	end
	for _, r in rep.results do
		add("  %-11s %s", r.status, r.id)
		if r.skipReason ~= nil then
			add("              " .. r.skipReason)
		end
		if #r.missingCapabilities > 0 then
			add("              missing: " .. table.concat(r.missingCapabilities, ", "))
		end
		for _, f in r.failures do
			add("              %s/%s: %s", f.phase, f.outcome, f.message)
		end
		if r.evidence ~= nil then
			for _, m in r.evidence.measurements do
				add("              " .. measurementLine(m))
			end
		end
	end
	add("%d passed, %d failed, %d skipped, %d unsupported, %d timed out, %d cancelled (%d total)", counts(rep))
	return table.concat(lines, "\n")
end
return { format = format, append = append, counts = counts }
