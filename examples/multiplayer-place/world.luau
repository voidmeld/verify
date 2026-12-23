--!strict
--!nolint DeprecatedApi

local Order = require "./order"
local Probe = require "./probe"

type Object = {
	[string]: unknown,
	Name: string,
	Parent: unknown,
	SetAttribute: (Object, string, unknown) -> (),
	FindFirstChildOfClass: (Object, string) -> Object?,
	PlayerAdded: { Connect: (unknown, (Player) -> ()) -> () },
}
type Player = Probe.Spawner & { FindFirstChildOfClass: (Player, string) -> Object? }
type Globals = { game: { GetService: (unknown, string) -> Object }, Instance: { new: (string) -> Object } }

local REMOTES: { [string]: string } = {
	Event = "RemoteEvent",
	Trace = "RemoteEvent",
	Loose = "UnreliableRemoteEvent",
	Ask = "RemoteFunction",
	Late = "RemoteFunction",
	Queue = "RemoteEvent",
	Flood = "RemoteEvent",
	Shy = "UnreliableRemoteEvent",
}

return function(own: { read Name: string }?)
	if Order.beats(own, "server") then
		return
	end
	local globals: Globals = getfenv(0)
	local game, new = globals.game, globals.Instance.new
	local function mk(class: string, name: string, parent: unknown): Object
		local item = new(class)
		item.Name, item.Parent = name, parent
		return item
	end
	local folder = mk("Folder", "Lobby", nil)
	folder:SetAttribute("Score", 0)
	for name, class in REMOTES do
		mk(class, name, folder)
	end
	local starter = game:GetService "StarterGui"
	local interfaces: { [string]: boolean } = { Kept = false, Reset = true }
	for name, resets in interfaces do
		local gui = mk("ScreenGui", name, nil)
		gui.ResetOnSpawn, gui.Parent = resets, starter
	end
	mk("Tool", "Wand", game:GetService "StarterPack")
	local first = game:GetService "ReplicatedFirst"
	mk("Folder", "Early", first)
	for index = 1, 3 do
		local item = mk("Folder", "OrderEarly" .. index, nil)
		mk("Folder", "OrderChild", item)
		item.Parent = first
	end
	mk("Folder", "Marker", game:GetService("StarterPlayer"):FindFirstChildOfClass "StarterCharacterScripts")
	game:GetService("Players").PlayerAdded:Connect(function(player: Player)
		Probe.journal(player)
		player.CharacterAdded:Connect(function()
			mk("ScreenGui", "Greeting", player:FindFirstChildOfClass "PlayerGui")
		end)
	end)
	folder.Parent = game:GetService "ReplicatedStorage"
end
