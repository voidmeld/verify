--!strict
--!nolint DeprecatedApi

type Remote = { FireServer: (Remote, string) -> () }
type Storage = { WaitForChild: ((Storage, "Arrived") -> Remote) & ((Storage, "Greeting") -> unknown) }
type Player = { Name: string, WaitForChild: (Player, "PlayerGui") -> unknown }
type Gui = { Name: string, Parent: unknown }
type Label = Gui & { Text: string }
type Globals = {
	game: { GetService: ((unknown, "ReplicatedStorage") -> Storage) & ((unknown, "Players") -> { LocalPlayer: Player }) },
	Instance: { new: (("ScreenGui") -> Gui) & (("TextLabel") -> Label) },
	require: (unknown) -> (string) -> string,
}

local g: Globals = getfenv(0)
local storage = g.game:GetService "ReplicatedStorage"
local player = g.game:GetService("Players").LocalPlayer
local screen, label = g.Instance.new "ScreenGui", g.Instance.new "TextLabel"
screen.Name, label.Name, label.Text = "Hud", "Welcome", g.require(storage:WaitForChild "Greeting")(player.Name)
label.Parent, screen.Parent = screen, player:WaitForChild "PlayerGui"
storage:WaitForChild("Arrived"):FireServer(label.Text)
