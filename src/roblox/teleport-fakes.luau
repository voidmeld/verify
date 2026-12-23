--!strict
local Env = require "./environment-types"
local Data = require "./message-data"

type Inst = Env.Instance
local WEAK = { __mode = "ks" }
local joins: { [Inst]: unknown }, arrivals: { [Inst]: unknown } = setmetatable({}, WEAK), setmetatable({}, WEAK)

local function setJoinData(env: Env.Environment, player: Inst, data: { [string]: unknown })
	assert(env.isAlive(player) and player:IsA "Player", "join data requires a live Player in this environment")
	joins[player] = Data.copy(data, true)
end
local function setLocalPlayerTeleportData(env: Env.Environment, svc: Inst, data: unknown)
	assert(
		env.isAlive(svc) and svc:IsA "TeleportService",
		"teleport data requires a live TeleportService in this environment"
	)
	arrivals[svc] = Data.copy(data, true)
end
local function attach(env: Env.Environment)
	local options: { [Inst]: unknown } = setmetatable({}, WEAK)
	env.fake("TeleportOptions.SetTeleportData", function(obj: Inst, v: unknown)
		options[obj] = Data.copy(v, true)
	end)
	env.fake("TeleportOptions.GetTeleportData", function(obj: Inst): unknown
		return Data.copy(options[obj], true)
	end)
	env.fake("Player.GetJoinData", function(p: Inst): unknown
		return Data.copy(joins[p] or {}, true)
	end)
	env.fake("TeleportService.GetLocalPlayerTeleportData", function(s: Inst): unknown
		return Data.copy(arrivals[s], true)
	end)
	env.onClone(function(src, dst)
		if src:IsA "TeleportOptions" then
			options[dst] = Data.copy(options[src], true)
		end
	end)
end

return { attach = attach, setJoinData = setJoinData, setLocalPlayerTeleportData = setLocalPlayerTeleportData }
