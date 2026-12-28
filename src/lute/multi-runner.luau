--!strict

local fs = require "@std/fs"
local Core = require "../core"
local ScenarioResult = require "../core/scenario-result"
local Shape = require "../core/shape"
local Files = require "./files"
local Platform = require "./platform"
local Wire = require "./wire"

export type HostName = "studio" | "simulator"
export type Scenario = {
	read id: string,
	read entry: string,
	read hosts: { HostName },
	read actors: { string },
	read steps: { string }?,
	read caseId: string?,
	read selectCase: boolean?,
	read clientEntry: string?,
	read serverEntry: string?,
	read players: number?,
	read deadlineSeconds: number,
}
export type Registry = { read [string]: Scenario }
export type Options = {
	read scenario: Scenario,
	read host: HostName?,
	read root: string,
	read runId: string,
	read revision: string,
	read frameworkDirectory: string?,
	read basePlace: (() -> string)?,
	read verbatim: { [string]: string }?,
	read roots: { string }?,
	read platform: ((options: Platform.Options) -> Platform.Result)?,
}
export type Stage = "base" | "launch" | "report" | "finished" | string
export type Outcome = {
	ok: boolean,
	scenario: string,
	host: HostName,
	runId: string,
	stage: Stage,
	reason: string?,
	actors: { [string]: number },
	durationMicros: number?,
	receipt: string,
}

local CONTRACT = "verify.multi-run.v1"

local function define(scenarios: { Scenario }): Registry
	assert(#scenarios > 0, "a multi-client registry needs at least one scenario")
	local registry: { [string]: Scenario } = {}
	for _, scenario in scenarios do
		local id = Shape.requiredString(scenario.id, "scenario id")
		assert(string.match(id, "^[%w][%w._%-]*$") ~= nil, id .. " is not a plain file name")
		assert(registry[id] == nil, id .. " is registered twice")
		Shape.requiredString(scenario.entry, id .. " entry")
		assert(#scenario.hosts > 0, id .. " names no host")
		assert(#scenario.actors > 0, id .. " names no actor")
		assert(
			scenario.deadlineSeconds > 0 and scenario.deadlineSeconds < math.huge,
			id .. " needs a positive finite deadline"
		)
		Shape.positiveInteger(scenario.players, 1, id .. " players")
		registry[id] = table.freeze(table.clone(scenario))
	end
	return table.freeze(registry)
end

local function select(registry: Registry, id: string, host: string?): (Scenario?, string?)
	local scenario = registry[id]
	if scenario == nil then
		return nil, "scenario_unknown"
	end
	for _, supported in scenario.hosts do
		if host == nil or supported == host then
			return scenario, nil
		end
	end
	return nil, "host_unsupported"
end

local function run(options: Options): Outcome
	local scenario = options.scenario
	local host: HostName = options.host or scenario.hosts[1]
	assert(table.find(scenario.hosts, host) ~= nil, ("%s does not run on %s"):format(scenario.id, host))
	Shape.requiredString(options.revision, "multi-client revision")
	assert(string.match(options.runId, "^[%w][%w._%-]*$") ~= nil, "a run id must be a plain file name")
	Files.ensureDirectory(options.root)
	local directory = options.root .. "/" .. options.runId
	assert(not fs.exists(directory), "the run directory already exists: " .. directory)
	fs.createDirectory(directory)
	local outcome: Outcome = {
		ok = false,
		scenario = scenario.id,
		host = host,
		runId = options.runId,
		stage = "launch",
		reason = "the run did not finish",
		actors = {},
		durationMicros = nil,
		receipt = directory .. "/receipt.json",
	}
	local function finish(stage: Stage, reason: string?, report: Core.Report?): Outcome
		outcome.stage, outcome.reason, outcome.ok = stage, reason, stage == "finished"
		fs.writeStringToFile(
			outcome.receipt,
			Wire.encode {
				contract = CONTRACT,
				runId = outcome.runId,
				scenario = outcome.scenario,
				host = outcome.host,
				revision = options.revision,
				ok = outcome.ok,
				stage = outcome.stage,
				reason = outcome.reason,
				actors = outcome.actors,
				steps = scenario.steps,
				durationMicros = outcome.durationMicros,
				report = report,
			}
		)
		return outcome
	end
	finish("launch", outcome.reason, nil)

	local basePlace: string? = nil
	if host == "studio" and options.basePlace ~= nil then
		local built, place = pcall(options.basePlace)
		if not built then
			return finish("base", tostring(place), nil)
		end
		basePlace = place
	end
	local caseId = scenario.caseId or scenario.id
	local studio = host == "studio"
	local launch: (Platform.Options) -> Platform.Result = options.platform or Platform.run
	local request: Platform.Options = {
		host = host,
		entry = scenario.entry,
		caseIds = if scenario.selectCase == true then { caseId } else nil,
		roots = options.roots,
		verbatim = if studio then options.verbatim else nil,
		frameworkDirectory = options.frameworkDirectory,
		output = directory,
		deadlineSeconds = scenario.deadlineSeconds,
		basePlace = basePlace,
		progressFile = directory .. "/progress.jsonl",
		clientEntry = if studio then scenario.clientEntry else nil,
		serverEntry = if studio then scenario.serverEntry else nil,
		players = if studio then scenario.players else nil,
	}
	local launched, ran = pcall(launch, request)
	if not launched then
		return finish("launch", tostring(ran), nil)
	end
	local decoded, report = pcall(Core.decode, ran.report)
	if not decoded then
		return finish("report", tostring(report), nil)
	end
	local result, actors, stage, reason = ScenarioResult.review(report, caseId, scenario.actors, scenario.steps)
	outcome.actors = actors or {}
	outcome.durationMicros = if result ~= nil then result.durationMicros else nil
	return finish(stage or "finished", reason, report)
end

return table.freeze { CONTRACT = CONTRACT, define = define, select = select, run = run }
