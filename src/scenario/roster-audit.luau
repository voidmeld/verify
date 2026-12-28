--!strict

local Shape = require "../core/shape"
local Wait = require "../core/wait"

export type Expected = { read id: string, read content: string? }
export type Observed = {
	read id: string,
	read content: string?,
	read embodied: boolean,
	read parts: number?,
	read requiredParts: number?,
	read standIns: { string }?,
}
export type Finding = { code: string, id: string, detail: string }
export type Reading = { ok: boolean, findings: { Finding }, series: { [string]: { number } } }
export type SettleOptions = { read clock: Wait.Ops, read timeoutSeconds: number, read pollSeconds: number? }

local function audit(expected: { Expected }, observed: { Observed }): Reading
	local findings: { Finding } = {}
	local series: { [string]: { number } } =
		{ roster_embodied = {}, roster_parts_missing = {}, roster_stand_ins = {}, roster_unexpected = {} }
	local function find(code: string, id: string, detail: string)
		findings[#findings + 1] = { code = code, id = id, detail = detail }
	end
	local wanted: { [string]: Expected }, seen: { [string]: Observed } = {}, {}
	for _, entry in expected do
		assert(entry.id ~= "" and wanted[entry.id] == nil, "expected roster ids must be distinct and nonempty")
		wanted[entry.id] = entry
	end
	if #expected == 0 then
		find("empty-roster", "roster", "nothing was expected")
	end
	local unexpected = 0
	for _, entry in observed do
		if wanted[entry.id] == nil then
			unexpected += 1
			find("unexpected", entry.id, "is not in the roster")
		elseif seen[entry.id] ~= nil then
			unexpected += 1
			find("duplicate", entry.id, "was observed twice")
		else
			seen[entry.id] = entry
		end
	end
	table.insert(series.roster_unexpected, unexpected)
	for _, want in expected do
		local entry = seen[want.id]
		local whole = entry ~= nil and entry.embodied
		if entry == nil then
			find("missing", want.id, "was not observed")
		elseif not entry.embodied then
			find("not-embodied", want.id, "has no body")
		elseif want.content ~= nil and entry.content ~= want.content then
			whole = false
			find("wrong-content", want.id, ("shows %s, expected %s"):format(tostring(entry.content), want.content))
		end
		table.insert(series.roster_embodied, if whole then 1 else 0)
		if entry == nil or not entry.embodied then
			continue
		end
		local short = math.max(0, (entry.requiredParts or 0) - (entry.parts or 0))
		table.insert(series.roster_parts_missing, short)
		if short > 0 then
			find("parts-missing", want.id, ("lacks %d of %d parts"):format(short, entry.requiredParts or 0))
		end
		local standIns = entry.standIns or {}
		table.insert(series.roster_stand_ins, #standIns)
		if #standIns > 0 then
			find("stand-in", want.id, "shows " .. table.concat(standIns, ", "))
		end
	end
	return { ok = #findings == 0, findings = findings, series = series }
end

local function settle(options: SettleOptions, read: () -> Reading): Reading
	local poll = Shape.positiveFinite(options.pollSeconds or 0.25, "roster pollSeconds")
	Shape.nonnegativeNumber(options.timeoutSeconds, "roster timeoutSeconds")
	local last: Reading? = nil
	local result = Wait.waitUntil({
		name = "roster",
		deadlineSeconds = options.timeoutSeconds,
		pollSeconds = assert(poll),
		probe = function(): (boolean, unknown, string?)
			local reading = read()
			last = reading
			return reading.ok, #reading.findings, nil
		end,
	}, options.clock)
	if last == nil or result.reason == "probe_threw" then
		error(result.detail or "the roster was not read", 0)
	end
	return last
end

return table.freeze { audit = audit, settle = settle }
