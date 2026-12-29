--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Entry = require "../roblox/case-entry"
local Attachments = require "./attachments"
local Bounded = require "./bounded"
local Evidence = require "./evidence"
local OpenCloud = require "./open-cloud"
local Files = require "./files"
local Place = require "./place"
local ProgressFile = require "./progress-file"
local Player = require "./player"
local Studio = require "./studio"
local Attach = require "./studio-attach"
local Wire = require "./wire"
local Logs = require "./studio-logs"

export type Options = {
	host: Entry.Host,
	entry: string,
	caseIds: { string }?,
	roots: { string }?,
	verbatim: { [string]: string }?,
	frameworkDirectory: string?,
	output: string?,
	deadlineSeconds: number?,
	place: string?,
	basePlace: string?,
	onProgress: ((Core.ProgressEvent) -> ())?,
	progressFile: string?,
	attach: Attach.Options?,
	cloud: OpenCloud.Options?,
	placeId: number?,
	clientEntry: string?,
	serverEntry: string?,
	players: number?,
	studioIdentity: Studio.Identity?,
	studioDevice: string?,
	context: ("Server" | "Client")?,
	finalCapture: boolean?,
	attachments: Core.AttachmentLimits?,
	attachmentSink: Attachments.Sink?,
	requiredMedia: { string }?,
	requiredEvidence: { Evidence.Requirement }?,
}
export type Result = { report: Core.Report, directory: string, reportPath: string, cloud: OpenCloud.Outcome? }

local absolute = Files.absolute
local HOSTS: { [string]: boolean } = { simulator = true, studio = true, player = true, ["open-cloud"] = true }

local function literalIds(ids: { string }?): string
	if ids == nil then
		return "nil"
	end
	local values: { string } = table.create<<string>>(#ids)
	for i, id in ids do
		values[i] = string.format("%q", id)
	end
	return "{" .. table.concat(values, ",") .. "}"
end

local function engineCode(framework: string, entry: string, ids: { string }?, host: string?, progress: boolean?): string
	local prog = if progress == true
		then ("local Progress = require(%s)\nlocal logger = game:GetService('LogService'):GetLogger(Progress.LOGGER)\nlocal progress = Progress.publisher(runId, progressToken, function(message, context) logger:Info(message, context) end)\n"):format(
			Place.moduleExpression(framework .. "/src/roblox/progress-channel.luau")
		)
		else "local progress = nil\n"
	return ("local Entry = require(%s)\nlocal Channel = require(%s)\nlocal factory = require(%s)\n%slocal report = Entry.run(factory, '%s', %s, progress, runId%s)\nreturn game:GetService('HttpService'):JSONEncode(Channel.envelope(runId, report))"):format(
		Place.moduleExpression(framework .. "/src/roblox/case-entry.luau"),
		Place.moduleExpression(framework .. "/src/roblox/report-channel.luau"),
		Place.moduleExpression(entry),
		prog,
		host or "studio",
		literalIds(ids),
		if host == nil or host == "studio" then ", " .. Logs.drain else ""
	)
end

local function failure(options: Options, status: "failed" | "timed_out", message: string): Core.Report
	return Core.syntheticReport {
		executor = "verify-run",
		environment = { host = assert(options.host), entry = options.entry },
		id = "verify:execution",
		name = "host execution",
		status = status,
		message = message,
	}
end

local function appendFailure(report: Core.Report, options: Options, name: string, message: string): Core.Report
	local present: { [string]: boolean } = {}
	for _, r in report.results do
		present[r.id] = true
	end
	local id = "verify:" .. name
	while present[id] do
		id ..= ":failure"
	end
	local failed = failure(options, "failed", message)
	failed.results[1].id = id
	return Core.merge({ report, failed }, "verify-run", { host = options.host, entry = options.entry })
end

local function carriesContent(report: Core.Report): boolean
	for _, result in report.results do
		for _, artifact in result.artifacts do
			if artifact.content ~= nil then
				return true
			end
		end
	end
	return false
end

local function run(options: Options): Result
	local directory = Files.claimDirectory(absolute(options.output or ".verify"))
	local framework, seconds = options.frameworkDirectory or ".", options.deadlineSeconds or 90
	local outcome: Core.BatchOutcome
	local cloud: OpenCloud.Outcome? = nil
	local unsupported: string? = nil
	local progressPath: string? = nil
	local ok, thrown = pcall(function()
		assert(seconds > 0 and seconds < math.huge, "deadline must be finite and positive")
		assert(options.entry ~= "", "entry module is required")
		if options.host ~= "studio" then
			assert(options.studioIdentity == nil, "studioIdentity requires the Studio host")
			assert(options.studioDevice == nil, "studioDevice requires the Studio host")
		end
		assert(HOSTS[options.host], "unknown host")
		if options.caseIds ~= nil then
			assert(#options.caseIds > 0, "case selection is empty")
			local seen: { [string]: boolean } = {}
			for _, id in options.caseIds do
				assert(id ~= "" and not seen[id], "empty or duplicate selected case")
				seen[id] = true
			end
		end
		progressPath = options.progressFile
			or (if options.onProgress ~= nil then directory .. "/progress.jsonl" else nil)
		if progressPath ~= nil then
			assert(options.host == "simulator" or options.host == "studio", "this host does not report progress")
			Files.removeIfPresent(progressPath)
			Files.removeIfPresent(progressPath .. ".diagnostics")
		end
		if options.host == "simulator" then
			local command = {
				"lute",
				"run",
				framework .. "/tools/run-worker.luau",
				absolute(options.entry),
				directory .. "/worker-report",
			}
			for _, id in options.caseIds or {} do
				command[#command + 1] = id
			end
			local env: { [string]: string }? = if progressPath ~= nil
				then { VERIFY_PROGRESS_FILE = absolute(progressPath), VERIFY_PROGRESS_RUN = directory }
				else nil
			local result = Bounded.run(command, seconds, nil, { env = env })
			fs.writeStringToFile(directory .. "/host.log", result.stdout .. result.stderr)
			outcome = if result.timedOut
				then { status = "timed_out", detail = "simulator process exceeded deadline" }
				elseif not result.ok then { status = "faulted", detail = result.stderr .. result.stdout }
				else {
					status = "returned",
					report = Wire.decode(fs.readFileToString(directory .. "/worker-report")),
				}
			Files.removeIfPresent(directory .. "/worker-report")
		elseif options.host == "studio" then
			assert(options.basePlace == nil or options.place == nil, "choose place or basePlace, not both")
			assert(options.basePlace == nil or options.attach == nil, "an attached Studio has no base place to merge")
			local place = options.place or directory .. "/fixture.rbxlx"
			local code = engineCode(framework, options.entry, options.caseIds, nil, progressPath ~= nil)
			local runner = options.place == nil and options.attach == nil
			if runner then
				local roots = { framework .. "/src/core", framework .. "/src/roblox" }
				for _, root in options.roots or {} do
					roots[#roots + 1] = root
				end
				local modules: { string } = { options.entry }
				local function bootstrap(entry: string?): string?
					if entry == nil then
						return nil
					end
					modules[#modules + 1] = entry
					return "require(" .. Place.moduleExpression(entry) .. ")()"
				end
				Place.build {
					output = place,
					basePlace = options.basePlace,
					roots = roots,
					modules = modules,
					verbatim = options.verbatim,
					clientSource = bootstrap(options.clientEntry),
					logCollectors = true,
					request = code,
					serverSource = bootstrap(options.serverEntry),
				}
			end
			outcome = Studio.run {
				attach = options.attach,
				place = place,
				code = code,
				runner = runner,
				worker = framework .. "/tools/studio-worker.luau",
				deadlineSeconds = seconds,
				directory = directory .. "/studio",
				players = options.players,
				identity = options.studioIdentity,
				device = options.studioDevice,
				context = options.context,
				finalCapture = options.finalCapture,
				progressFile = if progressPath ~= nil then absolute(progressPath) else nil,
			}
		elseif options.host == "open-cloud" then
			assert(options.cloud ~= nil, "open-cloud requires a connection with caller-supplied request and authorize")
			assert(options.players == nil, "open-cloud runs have no joined clients")
			local settings = table.clone(options.cloud)
			if options.deadlineSeconds ~= nil then
				settings.pollSeconds = options.deadlineSeconds
			end
			local finished = OpenCloud.connect(settings).run {
				code = engineCode(framework, options.entry, options.caseIds, "open-cloud"),
				runId = directory,
			}
			cloud = finished
			outcome = if finished.status == "returned"
				then { status = "returned", report = finished.report }
				else {
					status = if finished.status == "timed_out" then "timed_out" else "faulted",
					detail = OpenCloud.describe(finished),
				}
		else
			local able, reason = Player.supported()
			if not able then
				unsupported = reason
				outcome = { status = "faulted", detail = reason }
			else
				outcome = Player.run {
					placeId = assert(options.placeId, "Player requires --place-id"),
					runId = directory,
					entry = options.entry,
					caseIds = options.caseIds,
					deadlineSeconds = seconds,
				}
			end
		end
	end)
	local diagnostics: string? = nil
	if progressPath ~= nil and fs.exists(progressPath .. ".diagnostics") then
		local read, found = pcall(function()
			return Wire.parse(fs.readFileToString(progressPath .. ".diagnostics"))
		end)
		if read and type(found) == "table" then
			local rec = Wire.record(found)
			diagnostics = ("progress was degraded: %s frame(s) rejected, %s poll failure(s); %s"):format(
				tostring(rec.rejected),
				tostring(rec.failures),
				tostring(rec.first)
			)
		end
	end
	if progressPath ~= nil and options.onProgress ~= nil then
		for _, event in ProgressFile.read(progressPath, directory) do
			pcall(options.onProgress, event)
		end
	end
	local report: Core.Report
	if not ok then
		report = failure(options, "failed", tostring(thrown))
	elseif outcome.status == "returned" then
		local decoded, value = pcall(Core.decode, outcome.report)
		if not decoded then
			report = failure(options, "failed", tostring(value))
		elseif value.total == 0 then
			report = failure(options, "failed", "host returned an empty report")
		else
			report = value
			if options.caseIds ~= nil then
				local actual: { [string]: boolean } = {}
				for _, r in report.results do
					actual[r.id] = true
				end
				local matches = report.total == #options.caseIds
				for _, id in options.caseIds do
					matches = matches and actual[id] == true
				end
				if not matches then
					report = appendFailure(report, options, "selection", "host report does not match selected case ids")
				end
			end
		end
	elseif unsupported ~= nil then
		report = Core.syntheticReport {
			executor = "verify-run",
			environment = { host = assert(options.host), entry = options.entry },
			id = "verify:execution",
			name = "host execution",
			status = "unsupported",
			missingCapabilities = { "roblox-player-launcher" },
			limitations = { unsupported },
		}
	else
		report = failure(
			options,
			if outcome.status == "timed_out" then "timed_out" else "failed",
			outcome.detail or "host failed"
		)
	end
	if ok then
		if carriesContent(report) then
			local delivered, issues = Attachments.materialize(report, {
				directory = directory,
				sink = options.attachmentSink,
				limits = options.attachments,
				supported = options.host == "simulator" or options.host == "studio",
				host = options.host,
			})
			report = if #issues > 0
				then appendFailure(delivered, options, "attachments", table.concat(issues, "\n"))
				else delivered
		end
	end
	if diagnostics ~= nil and report.results[1] ~= nil then
		report.results[1].limitations[#report.results[1].limitations + 1] = diagnostics
	end
	local required: { Evidence.Requirement } = table.clone(options.requiredEvidence or {})
	if options.requiredMedia then
		for _, case in report.results do
			for _, mediaType in options.requiredMedia do
				required[#required + 1] = { caseId = case.id, mediaType = mediaType }
			end
		end
	end
	local evidence = Evidence.write(report, directory, required)
	if #evidence.issues > 0 then
		report = appendFailure(evidence.report, options, "evidence", table.concat(evidence.issues, "\n"))
		Evidence.finish(report, directory)
	else
		report = evidence.report
	end
	return { report = report, directory = directory, reportPath = evidence.reportPath, cloud = cloud }
end

return { run = run }
