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
local failures = {}
local function expect(name, got, want) if got ~= want then table.insert(failures, `{name}: got "{got}" want "{want}"`) end end
for _, class in { "Frame", "TextButton" } do
	local target = Instance.new(class); target.Size = UDim2.fromOffset(100, 40); target.Position = UDim2.fromOffset(100, 200); target.Parent = g
	local d = Instance.new("UIDragDetector"); d.ResponseStyle = Enum.UIDragDetectorResponseStyle.CustomOffset; d.Parent = target
	local log = {}
	local function rec(name) return function(p) table.insert(log, `{name}@{string.format("%.0f,%.0f", p.X, p.Y)}`) end end
	d.DragStart:Connect(rec("start")); d.DragContinue:Connect(rec("cont")); d.DragEnd:Connect(rec("end"))
	if target:IsA("GuiButton") then target.Activated:Connect(function() table.insert(log, "activated") end) end
	target.InputBegan:Connect(function(i) table.insert(log, "began:" .. i.UserInputType.Name) end)
	RS.RenderStepped:Wait()
	local p = Vector2.new(150, 220) + inset
	v:SendMousePosition(p); RS.RenderStepped:Wait()
	v:SendMouseButton(p, Enum.UserInputType.MouseButton1, true); RS.RenderStepped:Wait(); table.insert(log, "|pressed")
	local q = p + Vector2.new(10, 0); v:SendMousePosition(q); RS.RenderStepped:Wait(); table.insert(log, "|moved1")
	local r = p + Vector2.new(30, 5); v:SendMousePosition(r); RS.RenderStepped:Wait(); table.insert(log, "|moved2")
	v:SendMouseButton(r, Enum.UserInputType.MouseButton1, false); RS.RenderStepped:Wait(); RS.RenderStepped:Wait(); table.insert(log, "|released")
	expect(class .. " drag", table.concat(log, " "), "began:MouseMovement start@150,220 began:MouseButton1 |pressed cont@160,220 |moved1 cont@180,225 |moved2 end@180,225 |released")
	expect(class .. " position", tostring(target.Position), "{0, 100}, {0, 200}")
	expect(class .. " offset", tostring(d.DragUDim2), "{0, 30}, {0, 5}")
	table.clear(log)
	v:SendMousePosition(p)
	RS.RenderStepped:Wait()
	v:SendMouseButton(p, Enum.UserInputType.MouseButton1, true); RS.RenderStepped:Wait(); v:SendMouseButton(p, Enum.UserInputType.MouseButton1, false); RS.RenderStepped:Wait(); RS.RenderStepped:Wait()
	expect(class .. " tap", table.concat(log, " "), "start@150,220 began:MouseButton1 end@150,220")
	target:Destroy()
end
for _, case in { {"Frame", "Frame", false, "start end"}, {"Frame", "TextButton", false, "down click up"}, {"Frame", "Frame", true, "start end"}, {"TextButton", nil, false, "start end"} } do
	local target = Instance.new(case[1]); target.Size = UDim2.fromOffset(100, 40); target.Position = UDim2.fromOffset(100, 300); target.Parent = g
	local d = Instance.new("UIDragDetector"); d.ResponseStyle = Enum.UIDragDetectorResponseStyle.CustomOffset; d.Parent = target
	local child
	if case[2] then child = Instance.new(case[2]); child.Size = UDim2.fromScale(1, 1); child.Active = case[3]; child.Parent = target end
	local log = {}
	d.DragStart:Connect(function() table.insert(log, "start") end); d.DragEnd:Connect(function() table.insert(log, "end") end)
	local b = if target:IsA("GuiButton") then target elseif child and child:IsA("GuiButton") then child else nil
	if b then
		b.Activated:Connect(function() table.insert(log, "activated") end)
		b.MouseButton1Click:Connect(function() table.insert(log, "click") end)
		b.MouseButton1Down:Connect(function() table.insert(log, "down") end)
		b.MouseButton1Up:Connect(function() table.insert(log, "up") end)
	end
	RS.RenderStepped:Wait()
	local p = Vector2.new(150, 320) + inset
	v:SendMousePosition(p); RS.RenderStepped:Wait()
	v:SendMouseButton(p, Enum.UserInputType.MouseButton1, true); RS.RenderStepped:Wait(); v:SendMouseButton(p, Enum.UserInputType.MouseButton1, false); RS.RenderStepped:Wait(); RS.RenderStepped:Wait()
	expect(`{case[1]} over {case[2]} active {case[3]}`, table.concat(log, " "), case[4])
	target:Destroy()
end
for _, row in { {Vector2.new(1, 0), 30, 0}, {Vector2.new(0, 2), 0, 10}, {Vector2.new(1, 1), 20, 20} } do
 local target = Instance.new("Frame"); target.Size = UDim2.fromOffset(100, 40); target.Position = UDim2.fromOffset(100, 200); target.Parent = g
 local d = Instance.new("UIDragDetector"); d.ResponseStyle = Enum.UIDragDetectorResponseStyle.CustomOffset; d.DragStyle = Enum.UIDragDetectorDragStyle.TranslateLine; d.DragAxis = row[1]; d.Parent = target
 RS.RenderStepped:Wait()
 local p = Vector2.new(150, 220) + inset
 v:SendMousePosition(p); RS.RenderStepped:Wait(); v:SendMouseButton(p, Enum.UserInputType.MouseButton1, true); RS.RenderStepped:Wait()
 local q = p + Vector2.new(30, 10); v:SendMousePosition(q); RS.RenderStepped:Wait(); v:SendMouseButton(q, Enum.UserInputType.MouseButton1, false); RS.RenderStepped:Wait(); RS.RenderStepped:Wait()
 expect("line projection", d.DragUDim2, UDim2.fromOffset(row[2], row[3]))
 expect("line custom response", target.Position, UDim2.fromOffset(100, 200))
 target:Destroy()
end
for _, kind in {"zero", "reference", "rotation", "scale"} do
 local target = Instance.new("Frame"); target.Size = UDim2.fromOffset(100, 40); target.Position = UDim2.fromOffset(100, 200); target.Parent = g
 local d = Instance.new("UIDragDetector"); d.ResponseStyle = Enum.UIDragDetectorResponseStyle.CustomOffset; d.DragStyle = Enum.UIDragDetectorDragStyle.TranslateLine; d.Parent = target
 if kind == "zero" then d.DragAxis = Vector2.zero elseif kind == "reference" then d.ReferenceUIInstance = target elseif kind == "rotation" then target.Rotation = 20 else local s = Instance.new("UIScale"); s.Scale = 2; s.Parent = target end
 RS.RenderStepped:Wait()
 local p = target.AbsolutePosition + target.AbsoluteSize / 2 + inset; v:SendMousePosition(p)
 local ok, message = pcall(function() v:SendMouseButton(p, Enum.UserInputType.MouseButton1, true) end)
 expect(kind .. " refuses unmodeled line coordinates", ok, false)
 assert(string.find(tostring(message), "unsupported_simulated_input", 1, true))
 target:Destroy()
end
g:Destroy()
assert(#failures == 0, table.concat(failures, "\n"))
return true
]==]

it(
	"UIDragDetector reports drags and holds back button input as Studio 0.744 does",
	Client.matches("DragDetector", "input-drag-detector", 240, { probe }, { input = true })
)

return nil
