--!strict
local Environment = require "./environment-types"
local Vm = require "./value"

type Instance = Environment.Instance

local function defaults(assertInstance: (unknown) -> Instance): { [string]: unknown }
	local function findBy(service: Instance, byUserId: boolean, target: unknown): unknown
		local method = Vm.value(service.GetPlayers)
		assert(type(method) == "function", "GetPlayers must be a method")
		local found = method(service)
		assert(type(found) == "table", "GetPlayers must return a table")
		for _, candidate in found do
			local player = assertInstance(candidate)
			if (if byUserId then player.UserId else player.Character) == target then
				return player
			end
		end
		return nil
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
			return findBy(service, false, character)
		end,
		["Players.GetPlayerByUserId"] = function(service: Instance, userId: number): unknown
			return findBy(service, true, userId)
		end,
	}
end

return { defaults = defaults }
