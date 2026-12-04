--!strict

local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"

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

return { run = run, matches = matches }
