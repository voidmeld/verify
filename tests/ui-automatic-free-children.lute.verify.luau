--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = [==[
local pg = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local g = Instance.new("ScreenGui"); g.Parent = pg
local function frame(props, parent) local f = Instance.new("Frame"); for k, v in props do f[k] = v end; f.Parent = parent; return f end
local function case(name, mode, bProps, parentSize, childSize, childAt)
	local root = frame({ Size = UDim2.fromOffset(400, 300) }, g)
	local p = frame({ Size = UDim2.fromOffset(0, 0), AutomaticSize = Enum.AutomaticSize[mode] }, root)
	frame({ Size = UDim2.fromOffset(100, 20) }, p)
	local b = frame(bProps, p)
	task.wait(); task.wait()
	assert(p.AbsoluteSize == parentSize, name .. " parent " .. tostring(p.AbsoluteSize))
	assert(b.AbsoluteSize == childSize, name .. " child size " .. tostring(b.AbsoluteSize))
	assert(b.AbsolutePosition - p.AbsolutePosition == childAt, name .. " child at " .. tostring(b.AbsolutePosition - p.AbsolutePosition))
	root:Destroy()
end
case("offset x, centred y", "XY", { Size = UDim2.fromOffset(40, 10), Position = UDim2.new(0, 150, 0.5, 0), AnchorPoint = Vector2.new(0, 0.5) }, Vector2.new(190, 20), Vector2.new(40, 10), Vector2.new(150, 5))
case("trailing outside", "XY", { Size = UDim2.fromOffset(40, 10), Position = UDim2.new(1, 8, 0.5, 0), AnchorPoint = Vector2.new(0, 0.5) }, Vector2.new(148, 20), Vector2.new(40, 10), Vector2.new(108, 5))
case("leading outside", "XY", { Size = UDim2.fromOffset(40, 10), Position = UDim2.new(0, -30, 0.5, 0), AnchorPoint = Vector2.new(0, 0.5) }, Vector2.new(100, 20), Vector2.new(40, 10), Vector2.new(-30, 5))
case("tall centred", "XY", { Size = UDim2.fromOffset(40, 60), Position = UDim2.new(0, 0, 0.5, 0), AnchorPoint = Vector2.new(0, 0.5) }, Vector2.new(100, 45), Vector2.new(40, 60), Vector2.new(0, -15))
case("width only", "X", { Size = UDim2.fromOffset(40, 10), Position = UDim2.new(0, 150, 0.5, 0), AnchorPoint = Vector2.new(0, 0.5) }, Vector2.new(190, 0), Vector2.new(40, 10), Vector2.new(150, -5))
case("offset below", "XY", { Size = UDim2.fromOffset(40, 10), Position = UDim2.new(0, 150, 0, 30) }, Vector2.new(190, 40), Vector2.new(40, 10), Vector2.new(150, 30))
g:Destroy()
return true
]==]

it(
	"positioned children grow an automatic parent as Studio 0.744 does",
	Client.matches("AutomaticFree", "ui-automatic-free-children", 240, { probe }, { input = true })
)

return nil
