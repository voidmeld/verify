--!strict
--!nolint DeprecatedApi

type InputObject = {
	Position: { X: number, Y: number },
	UserInputState: { Name: string },
	UserInputType: { Name: string },
}
type Connection = { Disconnect: (Connection) -> () }
type Phase = "begin" | "move" | "end"
type Button = "left" | "right" | "middle"
export type Device = {
	read finger: (number, number, number, Phase) -> (),
	read mouse: (Button, number, number, boolean) -> (),
	read move: (number, number) -> (),
	read wheel: (number, number, number) -> (),
}

return function(device: Device): boolean
	local globals = getfenv(0)
	local game, task, Instance, UDim2, Enum = globals.game, globals.task, globals.Instance, globals.UDim2, globals.Enum
	local input, gui = game:GetService "UserInputService", game:GetService "GuiService"
	local screen = Instance.new "ScreenGui"
	screen.Parent = game.Players.LocalPlayer.PlayerGui
	local rows: { string } = {}
	local objects: { InputObject } = {}
	local connections: { Connection } = {}
	local function add(text: string)
		table.insert(rows, text)
	end
	local function button(name: string, x: number)
		local made = Instance.new "TextButton"
		made.Name, made.Text = name, ""
		made.Position, made.Size = UDim2.fromOffset(x, 100), UDim2.fromOffset(100, 80)
		made.Parent = screen
		for _, event in { "MouseButton1Down", "MouseButton1Up", "Activated" } do
			local connection: Connection = made[event]:Connect(function()
				add(name .. "." .. event)
			end)
			table.insert(connections, connection)
		end
	end
	button("Left", 100)
	button("Right", 400)
	for _, event in { "TouchStarted", "TouchMoved", "TouchEnded" } do
		local connection: Connection = input[event]:Connect(function(object: InputObject, processed: boolean)
			local index = table.find(objects, object)
			if not index then
				table.insert(objects, object)
				index = #objects
			end
			add(`{event} {index} {object.Position.X},{object.Position.Y} {object.UserInputState.Name} {processed}`)
		end)
		table.insert(connections, connection)
	end
	task.wait(0.1)
	local origin = gui:GetInsetArea(Enum.ScreenInsets.None).Min
	local function finger(id: number, x: number, y: number, phase: Phase)
		device.finger(id, x - origin.X, y - origin.Y, phase)
		task.wait(0.1)
	end
	add "both"
	finger(1, 150, 140, "begin")
	finger(2, 450, 140, "begin")
	add "second lifts first"
	finger(2, 450, 140, "end")
	finger(1, 150, 140, "end")
	add "first lifts first"
	finger(1, 150, 140, "begin")
	finger(2, 300, 250, "begin")
	finger(1, 150, 140, "end")
	finger(2, 320, 260, "move")
	finger(2, 320, 260, "end")
	add "slide off"
	finger(5, 150, 140, "begin")
	finger(9, 450, 140, "begin")
	finger(5, 300, 250, "move")
	finger(5, 300, 250, "end")
	finger(9, 450, 140, "end")
	for _, connection in connections do
		connection:Disconnect()
	end
	screen:Destroy()
	local expected: { string } = {
		"both",
		"Left.MouseButton1Down",
		"TouchStarted 1 150,140 Begin true",
		"Right.MouseButton1Down",
		"TouchStarted 2 450,140 Begin true",
		"second lifts first",
		"Right.MouseButton1Up",
		"Right.Activated",
		"TouchEnded 2 450,140 End true",
		"Left.MouseButton1Up",
		"Left.Activated",
		"TouchEnded 1 150,140 End true",
		"first lifts first",
		"Left.MouseButton1Down",
		"TouchStarted 3 150,140 Begin true",
		"TouchStarted 4 300,250 Begin false",
		"Left.MouseButton1Up",
		"Left.Activated",
		"TouchEnded 3 150,140 End true",
		"TouchMoved 4 320,260 Change false",
		"TouchEnded 4 320,260 End false",
		"slide off",
		"Left.MouseButton1Down",
		"TouchStarted 5 150,140 Begin true",
		"Right.MouseButton1Down",
		"TouchStarted 6 450,140 Begin true",
		"TouchMoved 5 300,250 Change false",
		"TouchEnded 5 300,250 End false",
		"Right.MouseButton1Up",
		"Right.Activated",
		"TouchEnded 6 450,140 End true",
	}
	local wrong: { string } = {}
	for index = 1, math.max(#rows, #expected) do
		if rows[index] ~= expected[index] then
			table.insert(wrong, `{index}: observed {rows[index]} expected {expected[index]}`)
		end
	end
	assert(#wrong == 0, "touch rows differ: " .. table.concat(wrong, "; "))
	return true
end
