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
	local game, task, Instance, UDim2 = globals.game, globals.task, globals.Instance, globals.UDim2
	local input, gui = game:GetService "UserInputService", game:GetService "GuiService"
	local screen = Instance.new "ScreenGui"
	screen.Parent = game.Players.LocalPlayer.PlayerGui
	local rows: { string } = {}
	local connections: { Connection } = {}
	local function add(text: string)
		table.insert(rows, text)
	end
	local inset = gui:GetGuiInset()
	local button = Instance.new "TextButton"
	button.Text = ""
	button.Position, button.Size = UDim2.fromOffset(100, 100), UDim2.fromOffset(200, 80)
	button.Parent = screen
	local scroller = Instance.new "ScrollingFrame"
	scroller.Position, scroller.Size = UDim2.fromOffset(400, 100), UDim2.fromOffset(200, 200)
	scroller.CanvasSize = UDim2.fromOffset(0, 1000)
	scroller.Parent = screen
	for _, event in
		{
			"MouseButton1Down",
			"MouseButton1Up",
			"MouseButton1Click",
			"MouseButton2Click",
			"Activated",
			"MouseEnter",
			"MouseLeave",
		}
	do
		local connection: Connection = button[event]:Connect(function()
			add("button." .. event)
		end)
		table.insert(connections, connection)
	end
	local function watch(event: string)
		local connection: Connection = input[event]:Connect(function(object: InputObject, processed: boolean)
			local kind = object.UserInputType.Name
			if kind ~= "MouseWheel" and string.find(kind, "^Mouse") then
				add(`{event} {kind} {object.Position.X},{object.Position.Y} {processed}`)
			end
		end)
		table.insert(connections, connection)
	end
	for _, event in { "InputBegan", "InputChanged", "InputEnded" } do
		watch(event)
	end
	task.wait(0.1)
	local function at(x: number, y: number): (number, number)
		return x + inset.X, y + inset.Y
	end
	local function move(x: number, y: number)
		device.move(at(x, y))
		task.wait(0.1)
	end
	local function mouse(name: Button, x: number, y: number, down: boolean)
		local px, py = at(x, y)
		device.mouse(name, px, py, down)
		task.wait(0.1)
	end
	move(50, 400)
	table.clear(rows)
	add "world buttons"
	mouse("middle", 50, 400, true)
	mouse("middle", 50, 400, false)
	mouse("right", 50, 400, true)
	mouse("right", 50, 400, false)
	add "drag off a button"
	mouse("left", 150, 140, true)
	move(150, 160)
	move(50, 400)
	mouse("left", 50, 400, false)
	add "click"
	mouse("left", 150, 140, true)
	mouse("left", 150, 140, false)
	add "wheel"
	do
		local px, py = at(500, 200)
		device.move(px, py)
		device.wheel(px, py, -1)
		task.wait(1)
		add(`canvas {math.round(scroller.CanvasPosition.Y)}`)
		device.wheel(px, py, -2)
		task.wait(1)
		add(`canvas {math.round(scroller.CanvasPosition.Y)}`)
		device.wheel(px, py, 1)
		task.wait(1)
		add(`canvas {math.round(scroller.CanvasPosition.Y)}`)
	end
	for _, connection in connections do
		connection:Disconnect()
	end
	screen:Destroy()
	local expected: { string } = {
		"world buttons",
		"InputChanged MouseMovement 50,400 false",
		"InputBegan MouseButton3 50,400 false",
		"InputChanged MouseMovement 50,400 false",
		"InputEnded MouseButton3 50,400 false",
		"InputChanged MouseMovement 50,400 false",
		"InputBegan MouseButton2 50,400 false",
		"InputChanged MouseMovement 50,400 false",
		"InputEnded MouseButton2 50,400 false",
		"drag off a button",
		"button.MouseEnter",
		"InputChanged MouseMovement 150,140 true",
		"button.MouseButton1Down",
		"InputBegan MouseButton1 150,140 true",
		"InputChanged MouseMovement 150,160 true",
		"button.MouseLeave",
		"InputChanged MouseMovement 50,400 false",
		"InputChanged MouseMovement 50,400 false",
		"InputEnded MouseButton1 50,400 false",
		"click",
		"button.MouseEnter",
		"InputChanged MouseMovement 150,140 true",
		"button.MouseButton1Down",
		"InputBegan MouseButton1 150,140 true",
		"InputChanged MouseMovement 150,140 true",
		"button.MouseButton1Click",
		"button.MouseButton1Up",
		"button.Activated",
		"InputEnded MouseButton1 150,140 true",
		"wheel",
		"button.MouseLeave",
		"InputChanged MouseMovement 500,200 false",
		"canvas 100",
		"canvas 300",
		"canvas 200",
	}
	local wrong: { string } = {}
	for index = 1, math.max(#rows, #expected) do
		if rows[index] ~= expected[index] then
			table.insert(wrong, `{index}: observed {rows[index]} expected {expected[index]}`)
		end
	end
	assert(#wrong == 0, "mouse rows differ: " .. table.concat(wrong, "; "))
	return true
end
