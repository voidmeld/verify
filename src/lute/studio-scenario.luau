--!strict

local fs = require "@std/fs"
local Core = require "../core"
local Provenance = require "../core/provenance"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Files = require "./files"
local Readback = require "./scenario-readback"
local Receipt = require "./studio-receipt"
local Viewport = require "./studio-viewport"

export type Place = { placeId: string, localFile: string }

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
		assert(id.ok and (id.text ~= "0" or name.ok) and matches(place, id.text, name.text), "scenario place mismatch")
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
export type Judgment = Receipt.Judgment
export type Lock = { path: string, owner: string }
export type Receipt = Receipt.Receipt
export type ReadbackNames = Readback.Names
export type ReadbackFields = Readback.Fields
export type RecordOptions = {
	attach: Attach.Options,
	place: Place,
	lock: Lock?,
	root: string,
	runId: string,
	scenarioId: string,
	actor: string?,
	device: string?,
	requiredImages: { string }?,
	requireClips: boolean?,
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

local function record(options: RecordOptions): Receipt.Receipt
	local id = options.runId
	assert(options.root ~= "" and id:match "^[%w_%-][%w_.%-]*$", "scenario needs a root and a plain run id")
	assert(options.scenarioId ~= "" and options.actor ~= "" and options.device ~= "", "empty scenario identity")
	assert(options.attach.mode ~= "play", "recorded scenarios start in Edit")
	checkLock(options.lock)
	Files.ensureDirectory(options.root)
	local directory = options.root .. "/" .. id
	fs.createDirectory(directory)
	local started = os.clock()
	local outcome, cleanup, data, studioId = run(options.attach, options.place, function(session)
		local settings, build = options.prepare(session, directory)
		checkLock(options.lock)
		return settings, { settings = settings, build = Provenance.copyBuild(build, "scenario build") }
	end)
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
		requiredImages = options.requiredImages,
		requireClips = options.requireClips,
		judge = options.judge,
	}, outcome)
end

return {
	run = run,
	matches = matches,
	record = record,
	checkLock = checkLock,
	viewport = Viewport,
	missingImages = Receipt.missingImages,
	sources = Readback.sources,
}
