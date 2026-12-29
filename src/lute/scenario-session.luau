--!strict
local fs = require "@std/fs"
local Shape = require "../core/shape"
local Files = require "./files"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Receipt = require "./studio-receipt"
export type Place = { read placeId: string, read localFile: string }
export type Lock = { read path: string, read owner: string }
local function matches(place: Place, id: string?, name: string?): boolean
	return (place.placeId ~= "0" and id == place.placeId) or (id == "0" and name == place.localFile)
end

local function connect(options: Attach.Options): Attach.Session
	assert(options.studioId ~= nil and options.studioId ~= "", "scenario requires a Studio id")
	local session, refusal = Attach.attach(options)
	if session == nil and refusal ~= nil and refusal.kind == "possibly_sent" then
		session, refusal = Attach.attach(options)
	end
	local opened = assert(session, if refusal then refusal.kind .. ": " .. refusal.detail else "attach failed")
	return opened
end

local function verifyPlace(opened: Attach.Session, place: Place)
	local id, name = opened.execute("Edit", "return tostring(game.PlaceId)"), opened.execute("Edit", "return game.Name")
	if not (id.ok and (id.text ~= "0" or name.ok) and matches(place, id.text, name.text)) then
		local fmt = "scenario place mismatch: wanted place %s or local file %s, found place %s named %s"
		error(fmt:format(place.placeId, place.localFile, id.text or "unreadable", name.text or "unreadable"), 0)
	end
end

local function run<T>(
	options: Attach.Options,
	place: Place,
	prepare: (Attach.Session) -> (Checkpoints.Options, T)
): (Checkpoints.Outcome, Attach.Cleanup, T, string)
	local opened = connect(options)
	local ok, outcome, metadata = pcall(function(): (Checkpoints.Outcome, T)
		verifyPlace(opened, place)
		local settings, data = prepare(opened)
		return Checkpoints.drive(opened, settings), data
	end)
	local cleanup = opened.close()
	if not ok then
		error(tostring(outcome) .. (if cleanup.acknowledged then "" else " (cleanup unacknowledged)"), 0)
	end
	return outcome, cleanup, metadata, opened.studio.id
end

local function checkLock(lock: Lock?)
	if lock then
		assert(
			lock.owner:match "%S" and fs.readFileToString(lock.path):match "^%s*(.-)%s*$" == lock.owner,
			"scenario lock is not held by the requested owner: " .. lock.path
		)
	end
end

local function checkDeclared(declared: unknown, label: string)
	assert(
		type(declared) == "table" and type(Shape.record(declared, label).names) == "table",
		label .. " needs the result of Scenario.checks.define"
	)
end

local function reserve(root: string, identity: Receipt.Identity): number
	Files.ensureDirectory(root)
	local dir = identity.directory
	local made, reason: unknown = pcall(function()
		fs.createDirectory(dir)
	end)
	if not made then
		error(("cannot reserve %s; use a run id without a directory: %s"):format(dir, tostring(reason)), 0)
	end
	local started = os.clock()
	Receipt.begin(identity)
	return started
end
return {
	connect = connect,
	verifyPlace = verifyPlace,
	run = run,
	matches = matches,
	checkLock = checkLock,
	checkDeclared = checkDeclared,
	reserve = reserve,
}
