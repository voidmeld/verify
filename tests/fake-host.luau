--!strict

local Verify = require "../src/core"

export type UnitRun = (harness: Verify.Harness) -> ()

export type Fault = {
	batch: string?,
	attempt: number?,
	status: Verify.BatchStatus,
	detail: string?,
	report: unknown?,
}

export type Options = {
	bind: ((Verify.Context) -> Verify.CaseHost)?,
	cancelled: (() -> boolean)?,
	name: string?,
	capabilities: { string }?,
	environment: { [string]: string }?,

	units: { [string]: UnitRun },

	latency: { [string]: number }?,
	faults: { Fault }?,
	clockStep: number?,
	maxParallelBatches: number?,

	completionOrder: ("index" | "reverse")?,
	dropped: { string }?,
	duplicated: { string }?,
	cancelAfter: number?,
	artifactPrefix: string?,
	artifactFailsFor: string?,
}

export type FakeHost = Verify.Host & {
	dispatched: { string },
	attemptsOf: (batchId: string) -> number,
}

local DEFAULT_CAPABILITIES = { "in-memory" }

local function matches(fault: Fault, batch: Verify.PlanBatch, attempt: number): boolean
	return (fault.batch == nil or fault.batch == batch.id) and (fault.attempt == nil or fault.attempt == attempt)
end

local function create(options: Options): FakeHost
	if type(options) ~= "table" or type(options.units) ~= "table" then
		error("a fake host needs a unit table", 2)
	end
	local name = options.name or "fake"
	local capabilities = options.capabilities or DEFAULT_CAPABILITIES
	local environment = options.environment or { runtime = "fake" }
	local step = options.clockStep or 0.001
	local latency: { [string]: number } = options.latency or {}
	local faults: { Fault } = options.faults or {}
	local completionOrder = options.completionOrder or "index"

	local ticks = 0
	local offset = 0
	local function now(): number
		ticks += 1
		return offset + ticks * step
	end

	local attempts: { [string]: number } = {}
	local dispatched: { string } = {}

	local function failed(unit: Verify.PlanUnit, phase: "load" | "registration", message: string): Verify.Report
		return Verify.syntheticReport {
			executor = name,
			environment = environment,
			capabilities = capabilities,
			id = ("unit:%s:%s"):format(unit.id, phase),
			source = unit.locator,
			name = unit.id,
			status = "failed",
			phase = phase,
			message = message,
		}
	end
	local function reportFor(batch: Verify.PlanBatch): Verify.Report
		local reports: { Verify.Report } = {}
		for _, unit in batch.units do
			offset += latency[unit.id] or 0
			local run = options.units[unit.id]
			if run == nil then
				table.insert(
					reports,
					failed(unit, "load", ("the fake host was given no work for unit %q"):format(unit.id))
				)
				continue
			end

			local harness = Verify.createHarness { now = now, source = unit.locator }
			local registered, thrown: unknown = pcall(run, harness)
			if not registered then
				table.insert(reports, failed(unit, "registration", tostring(thrown)))
				continue
			end
			table.insert(
				reports,
				harness:run {
					bind = options.bind,
					cancelled = options.cancelled,
					executor = name,
					capabilities = capabilities,
					environment = environment,
				}
			)
		end
		return Verify.merge(reports, name, environment)
	end

	local function runBatch(batch: Verify.PlanBatch): Verify.BatchOutcome
		local attempt = (attempts[batch.id] or 0) + 1
		attempts[batch.id] = attempt
		table.insert(dispatched, batch.id)
		offset += latency[batch.id] or 0
		for _, fault in faults do
			if matches(fault, batch, attempt) then
				return { status = fault.status, detail = fault.detail, report = fault.report }
			end
		end
		return { status = "returned", report = reportFor(batch) }
	end

	local host: FakeHost = {
		name = name,
		capabilities = capabilities,
		environment = environment,
		now = now,
		maxParallelBatches = options.maxParallelBatches,
		runBatch = runBatch,
		dispatched = dispatched,
		attemptsOf = function(batchId: string): number
			return attempts[batchId] or 0
		end,
	}

	if options.cancelAfter ~= nil then
		host.cancelled = function(): boolean
			return #dispatched >= options.cancelAfter
		end
	end

	if options.artifactPrefix ~= nil or options.artifactFailsFor ~= nil then
		host.artifact = function(unitId: string, artifact: Verify.Artifact): Verify.Artifact
			if options.artifactFailsFor ~= nil and artifact.name == options.artifactFailsFor then
				error(("the fake artifact sink refused %q"):format(artifact.name), 0)
			end
			local prefix = options.artifactPrefix
			if prefix == nil then
				return artifact
			end
			return {
				name = artifact.name,
				reference = ("%s%s/%s"):format(prefix, unitId, artifact.reference),
				mediaType = artifact.mediaType,
			}
		end
	end

	host.runBatches = function(batches: { Verify.PlanBatch }, deliver: (number, Verify.BatchOutcome) -> ())
		local outcomes: { { index: number, outcome: Verify.BatchOutcome, id: string } } = {}
		for _, batch in batches do
			table.insert(outcomes, { index = batch.index, outcome = runBatch(batch), id = batch.id })
		end
		for position = 1, #outcomes do
			local entry = outcomes[if completionOrder == "reverse" then #outcomes + 1 - position else position]
			if table.find(options.dropped or {}, entry.id) ~= nil then
				continue
			end
			deliver(entry.index, entry.outcome)
			if table.find(options.duplicated or {}, entry.id) ~= nil then
				deliver(entry.index, entry.outcome)
			end
		end
	end

	return host
end

return { create = create }
