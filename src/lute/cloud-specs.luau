--!strict

local Cloud = require "./open-cloud"
local Verify = require "../core"
local Wire = require "./wire"

export type Parity = { id: string, source: string?, cloud: string?, reference: string?, verdict: string }
export type Result = { report: Verify.Report, route: string, detail: string?, attempts: number, parity: { Parity } }
export type Options = {
	session: Cloud.Session?,
	input: Cloud.RunInput?,
	refusal: string?,
	localRun: () -> Verify.Report,
	admit: () -> (),
	reference: (() -> Verify.Report)?,
}

local function pack<T>(items: { T }, seconds: (T) -> number, limit: number?): ({ { T } }, { T })
	local budget = limit or 240
	assert(budget > 0 and budget < math.huge, "invalid task duration budget")
	local ordered: { { item: T, seconds: number, index: number } } = {}
	for index, item in items do
		local weight = seconds(item)
		assert(weight > 0 and weight < math.huge, "expected a positive duration estimate")
		table.insert(ordered, { item = item, seconds = weight, index = index })
	end
	table.sort(ordered, function(a: { seconds: number, index: number }, b: { seconds: number, index: number })
		return a.seconds > b.seconds or (a.seconds == b.seconds and a.index < b.index)
	end)
	local batches: { { T } } = {}
	local refused: { T } = {}
	local used: { number } = {}
	for _, entry in ordered do
		if entry.seconds > budget then
			table.insert(refused, entry.item)
			continue
		end
		local slot = #used + 1
		for i, total in used do
			if total + entry.seconds <= budget then
				slot = i
				break
			end
		end
		if batches[slot] == nil then
			batches[slot] = {}
		end
		table.insert(batches[slot], entry.item)
		used[slot] = (used[slot] or 0) + entry.seconds
	end
	return batches, refused
end

local function pacer(now: () -> number, sleep: (number) -> ())
	local nextCreate = -math.huge
	return function()
		while now() < nextCreate do
			sleep(nextCreate - now())
		end
		nextCreate = now() + 12.1
	end
end

local function parity(cloud: Verify.Report?, reference: Verify.Report?): { Parity }
	local rows: { Parity } = {}
	local indexed: { [string]: Parity } = {}
	local function add(report: Verify.Report?, remote: boolean)
		if not report then
			return
		end
		for _, item in report.results do
			local key = Wire.encode { item.source or "", item.id }
			local row = indexed[key]
			if not row then
				local created: Parity = { id = item.id, source = item.source, verdict = "uncompared" }
				row = created
				indexed[key] = row
				table.insert(rows, row)
			end
			if remote then
				assert(row.cloud == nil, "repeated cloud case " .. key)
				row.cloud = item.status
			else
				assert(row.reference == nil, "repeated reference case " .. key)
				row.reference = item.status
			end
			if cloud and reference then
				row.verdict = if row.cloud == row.reference then "match" else "mismatch"
			end
		end
	end
	add(cloud, true)
	add(reference, false)
	return rows
end

local function internal(outcome: Cloud.Outcome): boolean
	local failure = if outcome.task then outcome.task.error else nil
	local code = if type(failure) == "table" then Wire.record(failure).code else nil
	return outcome.state == "FAILED" and (code == "INTERNAL" or code == "INTERNAL_ERROR")
end

local function fixtureRefusal(outcome: Cloud.Outcome): string?
	if outcome.state ~= "COMPLETE" or not outcome.results or #outcome.results ~= 1 then
		return nil
	end
	local value = outcome.results[1]
	if type(value) == "string" then
		local ok, decoded = pcall(Wire.parse, value)
		value = if ok then decoded else nil
	end
	if type(value) == "table" then
		local row = Wire.record(value)
		if row.runId == outcome.runId and type(row.refusal) == "string" and row.report == nil then
			return row.refusal
		end
	end
	return nil
end

local function run(options: Options): Result
	local attempts = 0
	local function fallback(reason: string): Result
		local report = options.localRun()
		return { report = report, route = "local", detail = reason, attempts = attempts, parity = parity(nil, report) }
	end
	if not options.session or not options.input then
		return fallback(options.refusal or "no cloud workload")
	end
	local input = options.input
	assert(input.binding ~= "caller", "cloud specs require a run-bound report")
	for attempt = 1, 2 do
		options.admit()
		attempts = attempt
		local outcome = options.session.run(input)
		local refusal = fixtureRefusal(outcome)
		if refusal then
			return fallback(refusal)
		end
		if outcome.status == "returned" and outcome.report then
			local report = outcome.report
			return {
				report = report,
				route = "cloud",
				attempts = attempts,
				parity = parity(report, if options.reference then options.reference() else nil),
			}
		elseif outcome.delivery == "unsent" or outcome.status == "refused" then
			return fallback(Cloud.describe(outcome))
		elseif not internal(outcome) then
			error(Cloud.describe(outcome), 0)
		elseif attempt == 2 then
			return fallback(Cloud.describe(outcome))
		end
	end
	error("cloud attempts exhausted", 0)
end

return { pack = pack, pacer = pacer, run = run, parity = parity }
