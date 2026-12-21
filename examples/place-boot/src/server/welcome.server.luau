--!strict
--!nolint DeprecatedApi

type Player = { Name: string, SetAttribute: (Player, string, unknown) -> () }
type Remote = {
	Name: string,
	Parent: unknown,
	OnServerEvent: { Connect: (unknown, (Player, string) -> ()) -> unknown },
}
type Globals = {
	game: { GetService: (unknown, "ReplicatedStorage") -> unknown },
	Instance: { new: ("RemoteEvent") -> Remote },
}

local globals: Globals = getfenv(0)
local remote = globals.Instance.new "RemoteEvent"
remote.Name = "Arrived"
remote.Parent = globals.game:GetService "ReplicatedStorage"
remote.OnServerEvent:Connect(function(player: Player, shown: string)
	player:SetAttribute("Welcomed", shown)
end)
