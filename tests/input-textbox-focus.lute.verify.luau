--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = [==[
local RS = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local v = UIS:CreateVirtualInput()
local pg = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local g = Instance.new("ScreenGui"); g.Parent = pg
local inset = game:GetService("GuiService"):GetGuiInset()
local log = {}
local box = Instance.new("TextBox"); box.Size = UDim2.fromOffset(200, 40); box.Position = UDim2.fromOffset(100, 200); box.Text = "Racer"; box.ClearTextOnFocus = true; box.TextSize = 16; box.Parent = g
local other = Instance.new("Frame"); other.Size = UDim2.fromOffset(100, 40); other.Position = UDim2.fromOffset(400, 200); other.Active = true; other.Parent = g
box.Focused:Connect(function() table.insert(log, "focused") end)
box.FocusLost:Connect(function(enter, input) table.insert(log, `lost:{enter}:{input and input.UserInputType.Name or "nil"}`) end)
box.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 then table.insert(log, "began") end end)
RS.RenderStepped:Wait()
local p = Vector2.new(150, 220) + inset
v:SendMousePosition(p); RS.RenderStepped:Wait()
v:SendMouseButton(p, Enum.UserInputType.MouseButton1, true); RS.RenderStepped:Wait(); table.insert(log, `|down focused={box:IsFocused()} text={box.Text}`)
v:SendMouseButton(p, Enum.UserInputType.MouseButton1, false); RS.RenderStepped:Wait(); RS.RenderStepped:Wait(); table.insert(log, `|up focused={box:IsFocused()} text={box.Text} cursor={box.CursorPosition}`)
v:SendTextInput("X"); RS.RenderStepped:Wait(); RS.RenderStepped:Wait(); table.insert(log, `|typed text={box.Text} cursor={box.CursorPosition}`)
local q = Vector2.new(450, 220) + inset
v:SendMousePosition(q); RS.RenderStepped:Wait()
v:SendMouseButton(q, Enum.UserInputType.MouseButton1, true); RS.RenderStepped:Wait(); table.insert(log, `|otherdown focused={box:IsFocused()}`)
v:SendMouseButton(q, Enum.UserInputType.MouseButton1, false); RS.RenderStepped:Wait(); RS.RenderStepped:Wait(); table.insert(log, `|otherup focused={box:IsFocused()}`)
local got = table.concat(log, " ")
local want = "focused began |down focused=true text= |up focused=true text= cursor=1 |typed text=X cursor=2 lost:false:MouseButton1 |otherdown focused=false |otherup focused=false"
g:Destroy()
assert(got == want, `got "{got}"`)
return true
]==]

it(
	"a click focuses an empty TextBox and a click elsewhere releases it as Studio 0.744 does",
	Client.matches("TextBoxFocus", "input-textbox-focus", 240, { probe }, { input = true })
)

return nil
