--!strict

local Core = require "../core"
local Provenance = require "../core/provenance"
local Gate = require "../gate"
local Wire = require "./wire"
local Types = require "../core/types"

local VERDICTS: { "release" | "deferred" | "selected" | "failed" } = { "release", "deferred", "selected", "failed" }
local KINDS: { "command" | "tests" | "build" | "native" | "benchmark" } =
	{ "command", "tests", "build", "native", "benchmark" }
local STATUSES: { "passed" | "failed" | "timed_out" | "unsupported" | "deferred" | "blocked" | "not_run" | "not_selected" } =
	{ "passed", "failed", "timed_out", "unsupported", "deferred", "blocked", "not_run", "not_selected" }
local OUTCOMES: { "returned" | "faulted" | "timed_out" | "cancelled" } =
	{ "returned", "faulted", "timed_out", "cancelled" }
local SEVERITIES: { "failure" | "limitation" } = { "failure", "limitation" }
local BATCHINGS: { "count" | "weighted" } = { "count", "weighted" }

local function str(v: unknown): string
	assert(type(v) == "string", "gate field must be a string")
	return v
end
local function num(v: unknown): number
	assert(type(v) == "number", "gate field must be a number")
	return v
end
local function bool(v: unknown): boolean
	assert(type(v) == "boolean", "gate field must be a boolean")
	return v
end
local function optStr(v: unknown): string?
	return if v == nil then nil else str(v)
end
local function optNum(v: unknown): number?
	return if v == nil then nil else num(v)
end
local function strings(v: unknown): { string }
	local arr = Wire.array(v)
	local result: { string } = table.create<<string>>(#arr)
	for i, item in arr do
		result[i] = str(item)
	end
	return result
end
local function choice<T>(v: unknown, options: { T }): T
	for _, option in options do
		if v == option then
			return option
		end
	end
	error("unknown gate field value: " .. tostring(v), 2)
end
local function mapRecords<T>(v: unknown, fn: ({ [string]: unknown }) -> T): { T }
	local arr = Wire.array(v)
	local result: { T } = table.create(#arr)
	for i, item in arr do
		result[i] = fn(Wire.record(item))
	end
	return result
end

local function producer(raw: { [string]: unknown }): Gate.Record
	local logEntry: { stdout: string, stderr: string, bytes: number, truncated: boolean, reference: string? }? = nil
	if raw.log ~= nil then
		local log = Wire.record(raw.log)
		logEntry = {
			stdout = str(log.stdout),
			stderr = str(log.stderr),
			bytes = num(log.bytes),
			truncated = bool(log.truncated),
			reference = optStr(log.reference),
		}
	end
	return {
		id = str(raw.id),
		kind = choice(raw.kind, KINDS),
		tier = optStr(raw.tier),
		why = optStr(raw.why),
		status = choice(raw.status, STATUSES),
		selected = bool(raw.selected),
		pulledByDependency = bool(raw.pulledByDependency),
		exitcode = optNum(raw.exitcode),
		timedOut = bool(raw.timedOut),
		durationMicros = num(raw.durationMicros),
		detail = optStr(raw.detail),
		log = logEntry,
		reportAccounted = bool(raw.reportAccounted),
		caseIds = strings(raw.caseIds),
		deselected = strings(raw.deselected),
		reused = bool(raw.reused),
		reuseReference = optStr(raw.reuseReference),
		deferral = optStr(raw.deferral),
		blockedBy = optStr(raw.blockedBy),
	}
end

local function decode(value: unknown): Gate.Outcome
	local raw = Wire.record(value)
	assert(raw.schemaVersion == Gate.SCHEMA_VERSION, "unsupported gate outcome schema")
	local sc, acc, exec = Wire.record(raw.scope), Wire.record(raw.acceptance), Wire.record(raw.execution)
	local prov = Wire.record(exec.provenance)
	return {
		schemaVersion = Gate.SCHEMA_VERSION,
		gate = str(raw.gate),
		digest = str(raw.digest),
		runId = str(raw.runId),
		build = if raw.build == nil then nil else Provenance.copyBuild(raw.build, "gate build"),
		scope = {
			complete = bool(sc.complete),
			label = str(sc.label),
			ids = strings(sc.ids),
			tiers = strings(sc.tiers),
			tags = strings(sc.tags),
			cases = strings(sc.cases),
			nameContains = optStr(sc.nameContains),
			sources = strings(sc.sources),
			selected = strings(sc.selected),
			notSelected = strings(sc.notSelected),
			skippedByTier = strings(sc.skippedByTier),
			deselected = strings(sc.deselected),
		},
		execution = {
			schemaVersion = num(exec.schemaVersion),
			capabilities = strings(exec.capabilities),
			batches = mapRecords(exec.batches, function(item): Types.BatchRecord
				return {
					id = str(item.id),
					index = num(item.index),
					units = strings(item.units),
					dispatched = bool(item.dispatched),
					attempts = num(item.attempts),
					outcome = if item.outcome == nil then nil else choice(item.outcome, OUTCOMES),
					reason = optStr(item.reason),
				}
			end),
			attempts = mapRecords(exec.attempts, function(item): Types.AttemptRecord
				return {
					batchId = str(item.batchId),
					batchIndex = num(item.batchIndex),
					attempt = num(item.attempt),
					status = choice(item.status, OUTCOMES),
					detail = optStr(item.detail),
					produced = bool(item.produced),
					verdictDigest = optStr(item.verdictDigest),
					durationMicros = num(item.durationMicros),
					adopted = bool(item.adopted),
				}
			end),
			facts = mapRecords(exec.facts, function(item): Types.Fact
				return {
					code = str(item.code),
					subject = str(item.subject),
					detail = str(item.detail),
					severity = choice(item.severity, SEVERITIES),
				}
			end),
			report = Core.decode(exec.report),
			provenance = {
				planId = str(prov.planId),
				planSchemaVersion = num(prov.planSchemaVersion),
				planDigest = str(prov.planDigest),
				unitCount = num(prov.unitCount),
				planUnitCount = num(prov.planUnitCount),
				complete = bool(prov.complete),
				host = str(prov.host),
				batchCount = num(prov.batchCount),
				parallelism = num(prov.parallelism),
				batching = choice(prov.batching, BATCHINGS),
			},
		},
		producers = mapRecords(raw.producers, producer),
		acceptance = {
			verdict = choice(acc.verdict, VERDICTS),
			releasable = bool(acc.releasable),
			complete = bool(acc.complete),
			reasons = strings(acc.reasons),
			passed = strings(acc.passed),
			failed = strings(acc.failed),
			deferred = strings(acc.deferred),
			reused = strings(acc.reused),
			notSelected = strings(acc.notSelected),
			skippedByTier = strings(acc.skippedByTier),
			deselected = strings(acc.deselected),
		},
	}
end

return { decode = decode }
