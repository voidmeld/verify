--!strict
--!nolint DeprecatedApi

type Object = {
	[string]: unknown,
	Name: string,
	Parent: unknown,
	SetAttribute: (Object, string, unknown) -> (),
}
type Globals = {
	game: { GetService: (unknown, string) -> Object },
	Instance: { new: (string) -> Object },
}

return function()
	local globals: Globals = getfenv(0)
	local storage = globals.game:GetService "ReplicatedStorage"
	local folder = globals.Instance.new "Folder"
	folder.Name = "Lobby"
	folder:SetAttribute("Score", 0)
	local remotes: { [string]: string } = {
		Event = "RemoteEvent",
		Loose = "UnreliableRemoteEvent",
		Ask = "RemoteFunction",
		Late = "RemoteFunction",
		Queue = "RemoteEvent",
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
	folder.Parent = storage
end
