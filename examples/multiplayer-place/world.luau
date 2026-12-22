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
type Globals = {
	game: { GetService: (unknown, string) -> Object },
	Instance: { new: (string) -> Object },
}

return function(own: { read Name: string }?)
	if Order.beats(own, "server") then
		return
	end
	local globals: Globals = getfenv(0)
	local storage = globals.game:GetService "ReplicatedStorage"
	local folder = globals.Instance.new "Folder"
	folder.Name = "Lobby"
	folder:SetAttribute("Score", 0)
	local remotes: { [string]: string } = {
		Event = "RemoteEvent",
		Trace = "RemoteEvent",
		Loose = "UnreliableRemoteEvent",
		Ask = "RemoteFunction",
		Late = "RemoteFunction",
		Queue = "RemoteEvent",
		Flood = "RemoteEvent",
		Shy = "UnreliableRemoteEvent",
	}
	for name, class in remotes do
		local remote = globals.Instance.new(class)
		remote.Name = name
		remote.Parent = folder
	end
	local starter = globals.game:GetService "StarterGui"
	local interfaces: { [string]: boolean } = { Kept = false, Reset = true }
	for name, resets in interfaces do
		local gui = globals.Instance.new "ScreenGui"
		gui.Name = name
		gui.ResetOnSpawn = resets
		gui.Parent = starter
	end
	local tool = globals.Instance.new "Tool"
	tool.Name = "Wand"
	tool.Parent = globals.game:GetService "StarterPack"
	local early = globals.Instance.new "Folder"
	early.Name = "Early"
	early.Parent = globals.game:GetService "ReplicatedFirst"
	for index = 1, 3 do
		local item, child = globals.Instance.new "Folder", globals.Instance.new "Folder"
		item.Name, child.Name = "OrderEarly" .. index, "OrderChild"
		child.Parent = item
		item.Parent = early.Parent
	end
	local marker = globals.Instance.new "Folder"
	marker.Name = "Marker"
	marker.Parent = globals.game:GetService("StarterPlayer"):FindFirstChildOfClass "StarterCharacterScripts"
	local players = globals.game:GetService "Players"
	local function greet(player: Player)
		Probe.journal(player)
		player.CharacterAdded:Connect(function()
			local gui = globals.Instance.new "ScreenGui"
			gui.Name = "Greeting"
			gui.Parent = player:FindFirstChildOfClass "PlayerGui"
		end)
	end
	players.PlayerAdded:Connect(greet)
	folder.Parent = storage
end
