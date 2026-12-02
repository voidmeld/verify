--!strict

local Environment = require "./environment-types"

type Instance = Environment.Instance

local function defaults(assertInstance: (unknown) -> Instance): { [string]: unknown }
	local function listed(service: Instance): { Instance }
		local found = service:GetPlayers()
		assert(type(found) == "table", "GetPlayers must return a table")
		local out: { Instance } = {}
		for _, candidate in found do
			out[#out + 1] = assertInstance(candidate)
		end
		return out
	end
	return {
		["Players.GetPlayers"] = function(service: Instance): { Instance }
			local out: { Instance } = {}
			for _, child in service:GetChildren() do
				if child.ClassName == "Player" then
					out[#out + 1] = child
				end
			end
			return out
		end,
		["Players.GetPlayerFromCharacter"] = function(service: Instance, character: Instance): unknown
			for _, player in listed(service) do
				if player.Character == character then
					return player
				end
			end
			return nil
		end,
		["Players.GetPlayerByUserId"] = function(service: Instance, userId: number): unknown
			for _, player in listed(service) do
				if player.UserId == userId then
					return player
				end
			end
			return nil
		end,
	}
end

return {
	defaults = defaults,
}
