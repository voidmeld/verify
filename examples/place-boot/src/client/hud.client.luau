--!strict
--!nolint DeprecatedApi

type Remote = { FireServer: (Remote, string) -> () }
type Storage = {
	WaitForChild: ((Storage, "Arrived") -> Remote) & ((Storage, "Greeting") -> unknown),
}
type Player = { Name: string, WaitForChild: (Player, "PlayerGui") -> unknown }
type Gui = { Name: string, Parent: unknown }
type Label = Gui & { Text: string }
type Globals = {
	game: {
		GetService: ((unknown, "ReplicatedStorage") -> Storage) & ((unknown, "Players") -> { LocalPlayer: Player }),
	},
	Instance: { new: (("ScreenGui") -> Gui) & (("TextLabel") -> Label) },
	require: (unknown) -> (string) -> string,
}

local globals: Globals = getfenv(0)
local storage = globals.game:GetService "ReplicatedStorage"
local player = globals.game:GetService("Players").LocalPlayer
local greet = globals.require(storage:WaitForChild "Greeting")

local screen = globals.Instance.new "ScreenGui"
screen.Name = "Hud"
local label = globals.Instance.new "TextLabel"
label.Name = "Welcome"
label.Text = greet(player.Name)
label.Parent = screen
screen.Parent = player:WaitForChild "PlayerGui"

storage:WaitForChild("Arrived"):FireServer(label.Text)
