--!strict
--!nolint DeprecatedApi

local Roblox = require "../../src/roblox"
local Input, Multi = Roblox.inputHost, Roblox.multiplayer

type Object = { WaitForChild: (Object, string) -> unknown, GetAttribute: (Object, string) -> unknown }
type Gui = { IgnoreGuiInset: boolean, Parent: unknown, Destroy: (Gui) -> () }
type Button = Roblox.InputGuiTarget & {
	Size: unknown,
	Position: unknown,
	Text: string,
	Parent: unknown,
	Activated: { Connect: (unknown, () -> ()) -> Roblox.MultiplayerConnection },
}
type Storage = {
	WaitForChild: ((unknown, "VerifyActors") -> Object & Roblox.MultiplayerRemote)
		& ((unknown, "Counter") -> { Value: number })
		& ((unknown, "Click") -> Roblox.MultiplayerRemote),
	GetAttribute: (unknown, string) -> unknown,
}
type Globals = {
	game: {
		GetService: ((unknown, "ReplicatedStorage") -> Storage)
			& ((unknown, "Players") -> { LocalPlayer: Object })
			& ((unknown, "CaptureService") -> { CaptureScreenshot: (unknown, (string) -> ()) -> () }),
	},
	Instance: { new: (("ScreenGui") -> Gui) & (("TextButton") -> Button) },
	UDim2: { fromOffset: (number, number) -> unknown },
	task: { wait: (number?) -> (), spawn: (() -> ()) -> () },
}

return function()
	local g: Globals = getfenv(0)
	local storage = g.game:GetService "ReplicatedStorage"
	local remote, counter, click =
		storage:WaitForChild "VerifyActors", storage:WaitForChild "Counter", storage:WaitForChild "Click"
	local input = assert(Input.native(), "supported virtual input unavailable")
	local gui, button = g.Instance.new "ScreenGui", g.Instance.new "TextButton"
	gui.IgnoreGuiInset, gui.Parent = true, g.game:GetService("Players").LocalPlayer:WaitForChild "PlayerGui"
	button.Size, button.Position, button.Text, button.Parent =
		g.UDim2.fromOffset(240, 100), g.UDim2.fromOffset(200, 200), "Advance shared state", gui
	button.Activated:Connect(function()
		click:FireServer(nil)
	end)
	local registry = Input.registry(input)
	registry.queries.counter = {
		run = function()
			return counter.Value
		end,
	}
	registry.queries.button = {
		run = function()
			return Input.screenCenter(button)
		end,
	}
	while not remote:GetAttribute "Armed" do
		g.task.wait()
	end
	local runId = storage:GetAttribute "VerifyRun"
	assert(type(runId) == "string")
	Multi.client {
		remote = remote,
		runId = runId,
		registry = registry,
		capabilities = { "action:input.pointer", "query:counter", "query:button" },
		now = os.clock,
		spawn = g.task.spawn,
		close = function()
			input.close()
			gui:Destroy()
		end,
		capture = function(name)
			local id: string? = nil
			g.game:GetService("CaptureService"):CaptureScreenshot(function(value)
				id = value
			end)
			local deadline = os.clock() + 8
			repeat
				g.task.wait()
			until id ~= nil or os.clock() > deadline
			return { { name = name, reference = assert(id, "capture callback timed out"), mediaType = "image/png" } }
		end,
	}
end
