--!strict

local Wire = require "./wire"

export type Identity = { placeId: number, universeId: number }

local function safeId(field: unknown): number
	assert(
		type(field) == "number" and field >= 1 and field <= 9007199254740991 and field % 1 == 0,
		"Studio identity IDs must be positive safe integers"
	)
	return field
end

local function read(value: unknown): Identity
	assert(type(value) == "table", "Studio identity requires placeId and universeId")
	local fields = Wire.record(value)
	for key in fields do
		assert(key == "placeId" or key == "universeId", "Unknown Studio identity field")
	end
	return { placeId = safeId(fields.placeId), universeId = safeId(fields.universeId) }
end

local function source(value: Identity): string
	local id = read(value)
	local place, universe = ("%.0f"):format(id.placeId), ("%.0f"):format(id.universeId)
	return ("assert(game:GetService('RunService'):IsStudio(), 'Studio identity requires Studio'); game:SetPlaceId(%s); game:SetUniverseId(%s); assert(game.PlaceId == %s and game.GameId == %s, 'Studio identity readback failed'); return 'verify-studio-identity-ok'"):format(
		place,
		universe,
		place,
		universe
	)
end

return { read = read, source = source }
