--!strict

local Core = require "../core"
local Shape = require "../core/shape"
local ReportChannel = require "./report-channel"

export type Launch = { runId: string, entry: string?, caseIds: { string }? }
export type Entry = { cases: { Core.NamedCase }, options: Core.RunOptions, now: () -> number }
export type Factory = (host: "player", runId: string) -> Entry

local LIMIT = 2048

local function launch(raw: unknown, decode: (string) -> unknown): Launch?
	if type(raw) ~= "string" or raw == "" or #raw > LIMIT then
		return nil
	end
	local decoded, value = pcall(decode, raw)
	if not decoded or type(value) ~= "table" or getmetatable(value) ~= nil then
		return nil
	end
	local fields = Shape.record(value, "launch data")
	local runId = fields.verifyRun
	if type(runId) ~= "string" or runId == "" or #runId > 256 then
		return nil
	end
	local entry = fields.verifyEntry
	if entry ~= nil and (type(entry) ~= "string" or entry == "") then
		return nil
	end
	local caseIds: { string }? = nil
	if fields.verifyCases ~= nil then
		local copied, ids = pcall(Shape.copyStrings, fields.verifyCases, "verifyCases")
		if not copied or #ids == 0 then
			return nil
		end
		local seen: { [string]: boolean } = {}
		for _, id in ids do
			if id == "" or seen[id] then
				return nil
			end
			seen[id] = true
		end
		caseIds = ids
	end
	return { runId = runId, entry = if type(entry) == "string" then entry else nil, caseIds = caseIds }
end

local function run(value: Launch, factory: Factory, encode: (unknown) -> string, emit: (string) -> ()): Core.Report
	local entry = factory("player", value.runId)
	local report = Core.runCases(entry.cases, entry.options, entry.now, value.caseIds)
	ReportChannel.publish(value.runId, report, encode, emit)
	return report
end

return { launch = launch, run = run }
