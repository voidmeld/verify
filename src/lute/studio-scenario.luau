--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Provenance = require "../core/provenance"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Files = require "./files"
local Parity = require "./scenario-parity"
local Readback = require "./scenario-readback"
local Receipt = require "./studio-receipt"
local Shape = require "../core/shape"
local Viewport = require "./studio-viewport"
local Checks = require "../scenario/checks"
local RunRecord = require "../scenario/run-record"

export type Place = { read placeId: string, read localFile: string }

local function matches(place: Place, id: string?, name: string?): boolean
	return (place.placeId ~= "0" and id == place.placeId) or (id == "0" and name == place.localFile)
end

local function run<T>(
	options: Attach.Options,
	place: Place,
	prepare: (Attach.Session) -> (Checkpoints.Options, T)
): (Checkpoints.Outcome, Attach.Cleanup, T, string)
	assert(options.studioId ~= nil and options.studioId ~= "", "scenario requires a Studio id")
	local session, refusal = Attach.attach(options)
	if session == nil and refusal ~= nil and refusal.kind == "possibly_sent" then
		session, refusal = Attach.attach(options)
	end
	local opened = assert(session, if refusal then refusal.kind .. ": " .. refusal.detail else "attach failed")
	local ok, outcome, metadata = pcall(function(): (Checkpoints.Outcome, T)
		local id = opened.execute("Edit", "return tostring(game.PlaceId)")
		local name = opened.execute("Edit", "return game.Name")
		if not (id.ok and (id.text ~= "0" or name.ok) and matches(place, id.text, name.text)) then
			error(
				("scenario place mismatch: wanted place %s or local file %s, found place %s named %s"):format(
					place.placeId,
					place.localFile,
					id.text or "unreadable",
					name.text or "unreadable"
				),
				0
			)
		end
		local settings, data = prepare(opened)
		return Checkpoints.drive(opened, settings), data
	end)
	local cleanup = opened.close()
	if not ok then
		error(tostring(outcome) .. (if cleanup.acknowledged then "" else " (cleanup unacknowledged)"), 0)
	end
	return outcome, cleanup, metadata, opened.studio.id
end

export type Viewport = Viewport.Viewport
export type Clip = Checkpoints.Clip
export type Observer = Checkpoints.Observer
export type Observation = Checkpoints.Observation
export type Judgment = Receipt.Judgment
export type Lock = { read path: string, read owner: string }
export type Receipt = Receipt.Receipt
export type SavedRun = Parity.Saved
export type ParityOptions = Parity.Options

export type RecordOptions = {
	attach: Attach.Options,
	place: Place,
	lock: Lock?,
	root: string,
	runId: string,
	scenarioId: string,
	actor: string?,
	device: string?,
	case: Receipt.Values?,
	requiredImages: { read [number]: string }?,
	requireClips: boolean?,
	checks: Checks.Declared?,
	prepare: (Attach.Session, string) -> (Checkpoints.Options, Core.EvidenceBuild),
	judge: (Checkpoints.Outcome, string) -> Receipt.Judgment,
}

local function checkLock(lock: Lock?)
	if lock then
		assert(
			lock.owner:match "%S" and fs.readFileToString(lock.path):match "^%s*(.-)%s*$" == lock.owner,
			"scenario lock is not held by the requested owner: " .. lock.path
		)
	end
end

local function reserve(root: string, id: string): string
	Files.ensureDirectory(root)
	local directory = root .. "/" .. id
	local made, reason: unknown = pcall(function()
		fs.createDirectory(directory)
	end)
	if not made then
		error(("cannot reserve %s; use a run id without a directory: %s"):format(directory, tostring(reason)), 0)
	end
	return directory
end

local function checkDeclared(declared: unknown, label: string)
	local complaint = label .. " needs the result of Scenario.checks.define"
	assert(type(declared) == "table" and type(Shape.record(declared, label).names) == "table", complaint)
end

local function checkIdentity(options: RecordOptions)
	assert(options.root ~= "" and options.runId:match "^[%w_%-][%w_.%-]*$", "scenario needs a root and a plain run id")
	assert(options.scenarioId ~= "" and options.actor ~= "" and options.device ~= "", "empty scenario identity")
	assert(options.attach.mode ~= "play", "recorded scenarios start in Edit")
	if options.checks ~= nil then
		checkDeclared(options.checks, "scenario checks")
	end
end

local function attempt(options: RecordOptions): (Receipt.Receipt, string?)
	checkIdentity(options)
	local id = options.runId
	local directory = reserve(options.root, id)
	local started = os.clock()
	local identity: Receipt.Identity = {
		directory = directory,
		runId = id,
		scenarioId = options.scenarioId,
		device = options.device,
		case = options.case,
		checks = options.checks,
	}
	Receipt.begin(identity)
	local stage: Receipt.Stage = "lock"
	local driven: Checkpoints.Outcome? = nil
	local closed: Attach.Cleanup? = nil
	local ok, written = pcall(function(): Receipt.Receipt
		checkLock(options.lock)
		stage = "attach"
		local outcome, cleanup, data, studioId = run(options.attach, options.place, function(session)
			stage = "prepare"
			local settings, build = options.prepare(session, directory)
			local copied = Provenance.copyBuild(build, "scenario build")
			stage = "lock"
			checkLock(options.lock)
			stage = "drive"
			return settings, { settings = settings, build = copied }
		end)
		driven, closed = outcome, cleanup
		stage = "receipt"
		local held, problem = pcall(checkLock, options.lock)
		if not held then
			outcome.status, outcome.detail = "faulted", tostring(problem)
		end
		return Receipt.write({
			directory = directory,
			runId = id,
			scenarioId = options.scenarioId,
			build = data.build,
			studioId = studioId,
			settings = data.settings,
			cleanup = cleanup,
			elapsedSeconds = os.clock() - started,
			actor = options.actor or data.settings.context or "Client",
			device = options.device,
			case = options.case,
			requiredImages = options.requiredImages,
			requireClips = options.requireClips,
			checks = options.checks,
			judge = options.judge,
		}, outcome)
	end)
	if ok then
		return written, nil
	end
	local detail = tostring(written)
	local saved, receipt = pcall(Receipt.stopped, identity, {
		elapsedSeconds = os.clock() - started,
		stage = stage,
		detail = detail,
		outcome = driven,
		cleanup = closed,
	})
	if not saved then
		error(("%s\nthe receipt could not be written: %s"):format(detail, tostring(receipt)), 0)
	end
	return receipt, detail
end

local function record(options: RecordOptions): Receipt.Receipt
	local receipt, failure = attempt(options)
	if failure ~= nil then
		error(("%s (receipt %s)"):format(failure, receipt.path), 0)
	end
	return receipt
end

export type Axis = { read name: string, read values: { read [number]: string | number } }
export type Case = { name: string, viewport: Viewport, values: Receipt.Values }

export type SweepOptions = {
	attach: Attach.Options,
	place: Place,
	lock: Lock?,
	root: string,
	scenarioId: string,
	actor: string?,
	requiredImages: { read [number]: string }?,
	requireClips: boolean?,
	stopAfterFailure: boolean?,
	viewports: { read [number]: Viewport },
	axes: { read [number]: Axis }?,
	checks: ((viewport: Viewport, case: Case) -> Checks.Declared)?,
	runId: (viewport: Viewport, case: Case) -> string,
	prepare: (Attach.Session, string, Viewport, Case) -> (Checkpoints.Options, Core.EvidenceBuild),
	judge: (Checkpoints.Outcome, string, Viewport, Case) -> Receipt.Judgment,
}
export type SweepEntry = {
	viewport: string,
	case: Case,
	runId: string,
	ok: boolean,
	receipt: Receipt.Receipt?,
	detail: string?,
}
export type Sweep = { ok: boolean, entries: { SweepEntry }, failed: { string }, skipped: { string } }

local function crossed(list: { Case }, axis: Axis): { Case }
	assert(#axis.values > 0, "sweep axis " .. axis.name .. " needs at least one value")
	local grown: { Case } = {}
	local taken: { [string]: boolean } = {}
	for _, case in list do
		for _, value in axis.values do
			local values: { [string]: string | number } = { [axis.name] = value }
			for other, chosen in case.values do
				values[other] = chosen
			end
			local name = Checkpoints.sanitize(("%s-%s_%s"):format(case.name, axis.name, tostring(value)))
			assert(not taken[name], ("sweep axis %s repeats the value %s"):format(axis.name, tostring(value)))
			taken[name] = true
			table.insert(grown, { name = name, viewport = case.viewport, values = values })
		end
	end
	return grown
end

local function cases(viewports: { read [number]: Viewport }, axes: { read [number]: Axis }?): { Case }
	assert(#viewports > 0, "a sweep needs at least one viewport")
	local list: { Case } = {}
	local views: { [string]: boolean } = {}
	for _, view in viewports do
		assert(view.name ~= "" and not views[view.name], "sweep viewports need distinct names: " .. view.name)
		views[view.name] = true
		table.insert(list, { name = view.name, viewport = view, values = {} })
	end
	local named: { [string]: boolean } = {}
	for _, axis in axes or {} do
		assert(axis.name ~= "" and not named[axis.name], "sweep axes need distinct names: " .. axis.name)
		named[axis.name] = true
		list = crossed(list, axis)
	end
	return list
end

local function sweep(options: SweepOptions): Sweep
	local ids: { [string]: boolean } = {}
	local planned: { { case: Case, runId: string, checks: Checks.Declared? } } = {}
	local declare = options.checks
	for _, case in cases(options.viewports, options.axes) do
		local id = options.runId(case.viewport, case)
		assert(not ids[id], "sweep run ids must differ for each case: " .. id)
		ids[id] = true
		local declared: Checks.Declared? = nil
		if declare ~= nil then
			declared = declare(case.viewport, case)
			checkDeclared(declared, "the sweep case " .. case.name)
		end
		table.insert(planned, { case = case, runId = id, checks = declared })
	end
	local result: Sweep = { ok = true, entries = {}, failed = {}, skipped = {} }
	for _, plan in planned do
		local case = plan.case
		local view = case.viewport
		if options.stopAfterFailure and not result.ok then
			table.insert(result.skipped, case.name)
			continue
		end
		local ok, receipt = pcall(function(): Receipt.Receipt
			local settings: RecordOptions = {
				attach = options.attach,
				place = options.place,
				lock = options.lock,
				root = options.root,
				runId = plan.runId,
				scenarioId = options.scenarioId,
				actor = options.actor,
				device = view.name,
				case = if options.axes ~= nil then case.values else nil,
				requiredImages = options.requiredImages,
				requireClips = options.requireClips,
				checks = plan.checks,
				prepare = function(
					session: Attach.Session,
					directory: string
				): (Checkpoints.Options, Core.EvidenceBuild)
					local prepared, build = options.prepare(session, directory, view, case)
					local drive = table.clone(prepared)
					assert(
						drive.viewport == nil or drive.viewport == view,
						"a sweep sets the viewport of each run: " .. view.name
					)
					drive.viewport = view
					return drive, build
				end,
				judge = function(outcome: Checkpoints.Outcome, directory: string): Receipt.Judgment
					return options.judge(outcome, directory, view, case)
				end,
			}
			return (attempt(settings))
		end)
		local entry: SweepEntry = { viewport = view.name, case = case, runId = plan.runId, ok = false }
		if ok then
			entry.ok, entry.receipt = RunRecord.passed(receipt), receipt
			entry.detail = receipt.detail or RunRecord.refusal(receipt)
		else
			entry.detail = tostring(receipt)
		end
		table.insert(result.entries, entry)
		if not entry.ok then
			result.ok = false
			table.insert(result.failed, case.name)
		end
	end
	return result
end

return {
	sweep = sweep,
	run = run,
	matches = matches,
	record = record,
	checkLock = checkLock,
	readRun = Parity.read,
	parity = Parity.compare,
	viewport = Viewport,
	missingImages = Receipt.missingImages,
	sources = Readback.sources,
}
