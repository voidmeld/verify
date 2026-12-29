--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = [==[
local pg = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local g = Instance.new("ScreenGui"); g.Parent = pg
local function frame(props, parent) local f = Instance.new("Frame"); for k, v in props do f[k] = v end; f.Parent = parent; return f end
local function case(name, mode, base, direction, want, kids, options)
	options = options or {}
	local root = frame({ Size = UDim2.fromOffset(400, 300) }, g)
	local host = if options.host then frame({ Size = options.host }, root) else root
	local p = frame({ Size = base, AutomaticSize = Enum.AutomaticSize[mode] }, host)
	if options.padded then
		local pad = Instance.new("UIPadding")
		pad.PaddingLeft, pad.PaddingRight, pad.Parent = UDim.new(0, 10), UDim.new(0, 20), p
	end
	if direction then
		local l = Instance.new("UIListLayout")
		l.FillDirection, l.Padding, l.Parent = Enum.FillDirection[direction], UDim.new(0, options.gap or 0), p
	end
	local made = {}
	for index, kid in kids do made[index] = frame({ Size = kid[1], Position = kid[4] or UDim2.new() }, p) end
	task.wait(); task.wait()
	assert(p.AbsoluteSize == want, name .. " parent " .. tostring(p.AbsoluteSize))
	for index, kid in kids do
		local size, at = made[index].AbsoluteSize, made[index].AbsolutePosition - p.AbsolutePosition
		assert(size == kid[2], name .. " child " .. index .. " size " .. tostring(size))
		assert(at == kid[3], name .. " child " .. index .. " at " .. tostring(at))
	end
	root:Destroy()
end
local v2, wide, half = Vector2.new, UDim2.fromOffset(100, 20), UDim2.new(0.5, 0, 0, 10)
case("two scales", "X", UDim2.fromOffset(0, 50), "Horizontal", v2(310, 50), {
	{ wide, v2(100, 20), v2(0, 0) },
	{ UDim2.new(0.25, 0, 0, 10), v2(77.5, 10), v2(100, 0) },
	{ UDim2.new(0.25, 10, 0, 10), v2(87.5, 10), v2(177.5, 0) },
})
case("padding and gap", "X", UDim2.fromOffset(0, 50), "Horizontal", v2(320, 50), {
	{ wide, v2(100, 20), v2(10, 0) },
	{ half, v2(145, 10), v2(115, 0) },
}, { padded = true, gap = 5 })
case("narrow parent", "X", UDim2.fromOffset(0, 50), "Horizontal", v2(200, 50), {
	{ wide, v2(100, 20), v2(0, 0) },
	{ half, v2(100, 10), v2(100, 0) },
}, { host = UDim2.fromOffset(200, 100) })
case("authored base", "X", UDim2.fromOffset(60, 50), "Horizontal", v2(300, 50), {
	{ wide, v2(100, 20), v2(0, 0) },
	{ half, v2(150, 10), v2(100, 0) },
})
case("vertical", "Y", UDim2.fromOffset(50, 0), "Vertical", v2(50, 250), {
	{ UDim2.fromOffset(20, 100), v2(20, 100), v2(0, 0) },
	{ UDim2.new(0, 10, 0.5, 0), v2(10, 125), v2(0, 100) },
})
case("free scale child", "Y", UDim2.fromOffset(50, 0), nil, v2(50, 120), {
	{ UDim2.fromOffset(20, 120), v2(20, 120), v2(0, 0) },
	{ UDim2.new(0, 10, 0.5, 0), v2(10, 60), v2(25, 0), UDim2.fromOffset(25, 0) },
})
g:Destroy()
return true
]==]

it(
	"scale children size an automatic list parent as Studio 0.744 does",
	Client.matches("AutomaticList", "ui-automatic-list-scale", 240, { probe }, { input = true })
)

return nil
