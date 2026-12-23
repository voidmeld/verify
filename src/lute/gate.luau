--!strict

local Shape = require "../core/shape"
local LuteRuntime = require "./runtime"
local Bounded = require "./bounded"
local Files = require "./files"
local Host = require "./host"
local Verify = require "../core"
local Cli = require "./gate-cli"
local Gate = require "../gate"
local Wire = require "./wire"
local Outcome = require "./gate-outcome"

type Runtime = LuteRuntime.Runtime

export type Options = {
	runId: string?,
	directory: string?,
	build: Verify.EvidenceBuild?,
	selection: Gate.Selection?,
	reuse: { [string]: Gate.Reuse }?,
	capabilities: { string }?,
	environment: { [string]: string }?,
	name: string?,
	logBytes: number?,
	pollSeconds: number?,
	processLimit: number?,
	observe: ((record: Gate.Record) -> ())?,
	command: { string }?,
	now: (() -> number)?,
	wait: ((seconds: number) -> ())?,
	fixtures: { { name: string, acquire: () -> (), release: (() -> ())? } }?,
}
export type CliOptions = { options: Options?, usage: string? }
export type Gate = {
	DEFAULT_DIRECTORY: string,
	run: (gate: Gate.Definition, options: Options?) -> Gate.Outcome,
	writeReport: (path: string, runId: string, report: Verify.Report) -> (),
	last: (gate: Gate.Definition, options: Options?) -> (Gate.Outcome?, string?),
	cli: (draft: Gate.Draft, args: { string }, options: CliOptions?) -> number,
}

local DEFAULT_DIRECTORY = ".lute/tmp/verify/gate"
local sequence = 0

local function safeName(id: string): string
	return (string.gsub(id, "[^%w%-_]", "-"))
end

local function substitute(argv: { string }, reportPath: string, job: Gate.Job): { string }
	local map = {
		report = reportPath,
		run = job.runId,
		tier = table.concat(job.tiers, ","),
		cases = table.concat(job.cases, ","),
	}
	local result: { string } = table.create<<string>>(#argv)
	for i, value in argv do
		result[i] = (string.gsub(value, "{(%a+)}", map))
	end
	return result
end

local function numbers(value: unknown): { [string]: number }
	local result: { [string]: number } = {}
	if type(value) == "table" then
		for k, v in value do
			if type(k) == "string" and type(v) == "number" then
				result[k] = v
			end
		end
	end
	return result
end

local function readWeights(text: string): Cli.Weights
	local parsed, value = pcall(Wire.parse, text)
	if not parsed or type(value) ~= "table" then
		return { producers = {}, files = {} }
	end
	local fields = Wire.record(value)
	return { producers = numbers(fields.producers), files = numbers(fields.files) }
end

local function create(runtime: Runtime): Gate
	local defaults = { "local-luau", "process" }
	for _, cap in Bounded.capabilities(runtime.bounded) do
		defaults[#defaults + 1] = cap
	end
	local files = Files.create(runtime.fs)

	local function writeReport(path: string, runId: string, report: Verify.Report)
		assert(runId ~= "", "a gate report needs the run id it was started with")
		runtime.fs.write(path, Wire.encode { runId = runId, report = Verify.decode(report) })
	end

	local function executor(options: Options, directory: string): Gate.Executor
		files.ensureDirectory(directory)
		local limit = options.processLimit or math.huge
		assert(
			limit >= 1 and (options.processLimit == nil or (limit < math.huge and limit % 1 == 0)),
			"processLimit must be a positive integer"
		)
		local active, waitingCommands = 0, 0
		local clock, wait = runtime.time.clock, runtime.time.wait

		local function acquire(deadline: number, command: boolean): boolean
			while active >= limit or (options.processLimit ~= nil and not command and waitingCommands > 0) do
				local remaining = deadline - clock()
				if remaining <= 0 then
					return false
				end
				wait(math.min(0.005, remaining))
			end
			if clock() >= deadline then
				return false
			end
			active += 1
			return true
		end

		local function start(job: Gate.Job): Gate.Task
			local stem = directory .. "/" .. safeName(job.id)
			local result: Gate.JobOutcome? = nil
			local function poll(): Gate.JobOutcome?
				return result
			end
			if job.kind == "tests" then
				local units: { Verify.PlanUnitDraft } = {}
				for i, locator in job.locators do
					units[i] = { id = job.id .. ":" .. locator, locator = locator }
				end
				local host = Host.create({
					worker = Shape.checkedString(job.worker),
					command = job.command or options.command,
					directory = stem .. "-worker",
					deadlineSeconds = job.deadlineSeconds,
					name = "verify-gate-tests",
					arguments = job.args,
				}, runtime)
				local started, reports, runBatch = clock(), {}, host.runBatch
				host.runBatch = function(batch: Verify.PlanBatch): Verify.BatchOutcome
					if not acquire(started + job.deadlineSeconds, false) then
						return {
							status = "timed_out",
							detail = "not started: the producer deadline elapsed while waiting for a process slot",
						}
					end
					local remaining = job.deadlineSeconds - (clock() - started)
					if remaining <= 0 then
						active -= 1
						return { status = "timed_out", detail = "not started: the producer deadline elapsed" }
					end
					local bounded = table.clone(batch)
					bounded.deadlineSeconds = math.min(remaining, batch.deadlineSeconds or remaining)
					local ran, outcome = pcall(runBatch, bounded)
					active -= 1
					if not ran then
						error(outcome, 0)
					end
					if (job.isolate or job.workers > 1) and outcome.status == "returned" and outcome.report ~= nil then
						reports[#reports + 1] = Verify.decode(outcome.report)
					end
					return outcome
				end
				runtime.time.spawn(function()
					local plan: Verify.PlanDraft = {
						id = job.id,
						units = units,
						policy = {
							batchCount = if job.isolate then #units else math.min(#units, job.workers),
							maxParallelBatches = job.workers,
							deadlineSeconds = if job.isolate
								then job.sourceDeadlineSeconds or job.deadlineSeconds
								else job.deadlineSeconds,
							runDeadlineSeconds = job.deadlineSeconds,
							caseIdStyle = "bare",
						},
					}
					local ran, execution = pcall(function()
						local exec = Verify.execute(plan, host)
						if job.isolate or job.workers > 1 then
							Verify.merge(reports, host.name, host.environment)
						end
						return exec
					end)
					result = {
						started = ran,
						exitcode = if ran then 0 else -1,
						timedOut = false,
						stdout = "",
						stderr = "",
						report = if ran then execution.report else nil,
						detail = if ran then nil else tostring(execution),
					}
				end)
				return { poll = poll }
			end

			local reportPath, logPath = stem .. ".report.json", stem .. ".log"
			files.removeIfPresent(reportPath)
			files.removeIfPresent(logPath)
			local argv = substitute(job.argv, reportPath, job)
			local deadline = clock() + job.deadlineSeconds
			waitingCommands += 1
			runtime.time.spawn(function()
				local acquired = acquire(deadline, true)
				waitingCommands -= 1
				local ran: Bounded.Result
				if acquired then
					ran = Bounded.runWith(
						argv,
						math.max(0.001, deadline - clock()),
						runtime.process.run,
						{ env = job.env, cwd = job.cwd },
						runtime.bounded
					)
					active -= 1
				else
					ran = {
						ok = false,
						exitcode = -1,
						stdout = "",
						stderr = "the producer deadline elapsed while waiting for a process slot",
						timedOut = true,
						unsupported = false,
					}
				end
				local started = ran.exitcode ~= -1 or ran.stderr == ""
				local document: unknown = nil
				local detail: string? = if started then nil else ran.stderr
				if started and not ran.timedOut and runtime.fs.exists(reportPath) then
					local read, text = pcall(runtime.fs.read, reportPath)
					if read then
						local parsed, value = pcall(Wire.parse, text)
						if parsed then
							document = value
						else
							detail = "the report file is unreadable: " .. tostring(value)
						end
					else
						detail = "the report file could not be read: " .. tostring(text)
					end
				elseif started and job.expectsReport and not ran.timedOut then
					detail = "no report file was written"
				end
				local logged = pcall(
					runtime.fs.write,
					logPath,
					("$ %s\nexit %d%s\n--- stdout ---\n%s\n--- stderr ---\n%s\n"):format(
						table.concat(argv, " "),
						ran.exitcode,
						if ran.timedOut then " (deadline exceeded)" else "",
						ran.stdout,
						ran.stderr
					)
				)
				result = {
					started = started,
					exitcode = ran.exitcode,
					timedOut = ran.timedOut,
					stdout = ran.stdout,
					stderr = if started then ran.stderr else "",
					report = document,
					detail = detail,
					logReference = if logged then logPath else nil,
				}
			end)
			return { poll = poll }
		end

		return { now = options.now or clock, wait = options.wait or wait, start = start }
	end

	local function run(gate: Gate.Definition, options: Options?): Gate.Outcome
		local settings: Options = options or {}
		local runId: string
		if settings.runId then
			runId = settings.runId
		else
			sequence += 1
			runId = ("gate-%d-%d-%d"):format(os.time(), math.floor(runtime.time.clock() * 1e6) % 1000000, sequence)
		end
		local baseDir = settings.directory or DEFAULT_DIRECTORY
		local directory = baseDir .. "/" .. safeName(runId)
		local declared = table.clone(defaults)
		for _, cap in settings.capabilities or {} do
			declared[#declared + 1] = cap
		end
		local environment: { [string]: string } = { runtime = "lute" }
		for k, v in settings.environment or {} do
			environment[k] = v
		end
		local outcome = Gate.run(gate, executor(settings, directory), {
			runId = runId,
			build = settings.build,
			selection = settings.selection,
			reuse = settings.reuse,
			capabilities = declared,
			environment = environment,
			name = settings.name,
			logBytes = settings.logBytes,
			pollSeconds = settings.pollSeconds,
			observe = settings.observe,
			fixtures = settings.fixtures,
		})
		local encoded = Wire.encode(outcome)
		runtime.fs.write(directory .. "/outcome.json", encoded)
		runtime.fs.write(baseDir .. "/latest.json", encoded)
		return outcome
	end

	local function last(gate: Gate.Definition, options: Options?): (Gate.Outcome?, string?)
		local path = (if options and options.directory then options.directory else DEFAULT_DIRECTORY) .. "/latest.json"
		if not runtime.fs.exists(path) then
			return nil, "no earlier outcome at " .. path
		end
		local parsed, value = pcall(function(): unknown
			return Wire.parse(runtime.fs.read(path))
		end)
		if not parsed or type(value) ~= "table" then
			return nil, "the earlier outcome is unreadable"
		end
		local fields = Wire.record(value)
		if fields.gate ~= gate.id or fields.digest ~= gate.digest then
			return nil, "the earlier outcome belongs to another gate definition"
		end
		local valid, outcome = pcall(Outcome.decode, fields)
		if not valid then
			return nil, "the earlier outcome is invalid: " .. tostring(outcome)
		end
		return outcome, nil
	end

	local function cli(draft: Gate.Draft, args: { string }, cliOptions: CliOptions?): number
		local settings: CliOptions = cliOptions or {}
		local base: Options = if settings.options then table.clone(settings.options) else {}
		local say = runtime.stdio.print
		local command, problem = Cli.parse(args)
		if command == nil then
			say(tostring(problem))
			say(settings.usage or Cli.USAGE)
			return 2
		end
		local only, specFiles = table.clone(command.only), command.files
		local slot = command.shard
		if slot ~= nil then
			local path = command.weights
			local weights: Cli.Weights = if path and runtime.fs.exists(path)
				then readWeights(runtime.fs.read(path))
				else { producers = {}, files = {} }
			local share = Cli.shard(draft, slot, weights, command.tiers)
			say(
				("gate: shard %d/%d runs %d producer(s) and %d spec file(s), about %d weighted seconds"):format(
					slot.index,
					slot.count,
					#share.only,
					#share.files,
					math.floor(share.load)
				)
			)
			if #share.only == 0 and #share.files == 0 then
				return 0
			end
			only, specFiles = share.only, share.files
		end
		local narrowed, absent = Cli.narrow(draft, specFiles, only)
		if narrowed == nil then
			say(tostring(absent))
			return 2
		end
		local gate = Gate.define(narrowed)
		if command.list then
			say(Gate.list(gate))
			return 0
		end
		local previous, missing = last(gate, base)
		if command.explain ~= nil then
			if previous == nil then
				say(tostring(missing))
				return 1
			end
			say(
				Gate.explain(previous, command.explain)
					or ("nothing named " .. command.explain .. " in the last outcome")
			)
			return 0
		end
		local selection: Gate.Selection? = nil
		if command.rerun then
			if previous == nil then
				say(tostring(missing))
				return 1
			end
			selection = Gate.rerun(previous)
			if selection == nil then
				say "gate: the last outcome has nothing to rerun"
				return 0
			end
		elseif #only > 0 or #command.tiers > 0 or #command.cases > 0 or command.name ~= nil then
			local selected: Gate.Selection = {
				ids = if #only > 0 then only else nil,
				tiers = if #command.tiers > 0 then command.tiers else nil,
				cases = if #command.cases > 0 then command.cases else nil,
				nameContains = command.name,
			}
			selection = selected
		end
		base.selection = selection
		base.observe = base.observe
			or function(record: Gate.Record)
				say(("-> %-12s %s"):format(record.status, record.id))
			end
		local outcome = run(gate, base)
		local recordPath = command.recordWeights
		if recordPath ~= nil then
			local known: Cli.Weights = if runtime.fs.exists(recordPath)
				then readWeights(runtime.fs.read(recordPath))
				else { producers = {}, files = {} }
			local producerTimes: { Cli.ProducerTime } = {}
			for i, record in outcome.producers do
				producerTimes[i] = {
					id = record.id,
					timed = record.status == "passed" and record.kind ~= "tests",
					durationMicros = record.durationMicros,
				}
			end
			local results = outcome.execution.report.results
			local resultTimes: { Cli.ResultTime } = {}
			for i, r in results do
				resultTimes[i] = { source = r.source, durationMicros = r.durationMicros }
			end
			runtime.fs.write(recordPath, Wire.encode(Cli.measured(known, producerTimes, resultTimes)) .. "\n")
		end
		for _, record in outcome.producers do
			if record.status ~= "passed" and record.status ~= "not_selected" and record.status ~= "deferred" then
				say(("\n== %s: %s"):format(record.id, record.status))
				if record.detail ~= nil then
					say(record.detail)
				end
				if record.log ~= nil then
					say(record.log.stdout)
					say(record.log.stderr)
				end
			end
		end
		for _, r in outcome.execution.report.results do
			if r.status ~= "passed" and r.status ~= "skipped" and r.status ~= "unsupported" then
				say(
					("case %s: %s %s"):format(
						r.id,
						r.status,
						if r.failures[1] ~= nil then r.failures[1].message else ""
					)
				)
			end
		end
		say(Gate.format(outcome))
		local acc = outcome.acceptance
		if acc.verdict == "failed" then
			say(("gate: FAILED (%d producer(s))"):format(#acc.failed))
			return 1
		end
		say(
			if acc.verdict == "selected"
				then ("gate: NARROWED run passed (%d producer(s)); this is not the gate"):format(#acc.passed)
				elseif acc.verdict == "deferred" then ("gate: PASSED (%d producer(s); deferred: %s)"):format(
					#acc.passed,
					table.concat(acc.deferred, ", ")
				)
				else ("gate: PASSED (%d producer(s))"):format(#acc.passed)
		)
		return 0
	end

	return { cli = cli, DEFAULT_DIRECTORY = DEFAULT_DIRECTORY, run = run, writeReport = writeReport, last = last }
end

local bound = create(LuteRuntime)
return {
	create = create,
	cli = bound.cli,
	DEFAULT_DIRECTORY = bound.DEFAULT_DIRECTORY,
	run = bound.run,
	writeReport = bound.writeReport,
	last = bound.last,
}
