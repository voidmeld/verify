--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Core = require "../src/core"

local UNKNOWN = "你好"
local REFUSAL = "unsupported_text_metrics: character U+4F60 at byte 1"

local function mounted(caseContext: Core.Context)
	local roots: { Roblox.Instance } = {}
	local bridge = Lute.fixture.bridge(nil, {
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 800, Y = 600 }
			end,
		},
	})
	caseContext:defer(function()
		bridge.close()
	end)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local env, layout = bridge.environment, assert(bridge.layout)
	local screen = env.createInstance "ScreenGui"
	table.insert(roots, screen)
	local function add(className: string, parent: Roblox.Instance, properties: { [string]: unknown }): Roblox.Instance
		local object = env.createInstance(className, { Name = className, Parent = parent })
		if object:IsA "TextLabel" then
			object.FontFace, object.TextSize = library.Font.new "rbxasset://fonts/families/BuilderSans.json", 14
		end
		for name, value in properties do
			object[name] = value
		end
		return object
	end
	return { env = env, layout = layout, screen = screen, add = add, library = library }
end

local function refuses(object: Roblox.Instance, properties: { string }, message: string)
	for _, property in properties do
		expect(function()
			return object[property]
		end):toThrow(message)
	end
end

it("withholds only what an unknown text decides on a label of a fixed size", function(_, caseContext)
	local ui = mounted(caseContext)
	local size, automatic = ui.library.UDim2.fromOffset, ui.library.Enum.AutomaticSize
	local unknown = ui.add("TextLabel", ui.screen, { Name = "Title", Text = UNKNOWN, Size = size(40, 20) })
	local known = ui.add("TextLabel", ui.screen, { Text = "Hello", AutomaticSize = automatic.XY })
	ui.layout.step()
	expect(known.TextBounds):toEqual(ui.library.Vector2.new(27, 14))
	expect(known.AbsoluteSize):toEqual(ui.library.Vector2.new(27, 14))
	expect(unknown.AbsoluteSize):toEqual(ui.library.Vector2.new(40, 20))
	expect(unknown.AbsolutePosition):toEqual(ui.library.Vector2.new(0, 0))
	refuses(unknown, { "TextBounds", "TextFits" }, `{REFUSAL} (ScreenGui.Title)`)
end)

it("withholds the smallest container whose sizes follow from an unknown text", function(_, caseContext)
	local ui = mounted(caseContext)
	local size, automatic = ui.library.UDim2.fromOffset, ui.library.Enum.AutomaticSize
	local boxes = { "AbsoluteSize", "AbsolutePosition", "AbsoluteRotation" }
	local outside = ui.add("TextLabel", ui.screen, { Text = "Hello", Size = size(60, 20) })
	local free = ui.add("TextLabel", ui.screen, { Text = UNKNOWN, AutomaticSize = automatic.X })
	local row = ui.add("Frame", ui.screen, { Size = size(300, 40) })
	local list = ui.add("UIListLayout", row, {})
	ui.add("TextLabel", row, { Text = UNKNOWN, AutomaticSize = automatic.Y })
	local after = ui.add("Frame", row, { Size = size(10, 10) })
	local grown = ui.add("Frame", ui.screen, { AutomaticSize = automatic.XY })
	ui.add("TextLabel", grown, { Text = UNKNOWN, AutomaticSize = automatic.X })
	local inner = ui.add("Frame", ui.add("Folder", grown, {}), { Size = size(10, 10) })
	local canvas = ui.add("ScrollingFrame", ui.screen, { Size = size(90, 90), AutomaticCanvasSize = automatic.Y })
	ui.add("TextLabel", canvas, { Text = UNKNOWN, AutomaticSize = automatic.Y })
	local item = ui.add("Frame", canvas, { Size = size(10, 10) })
	ui.layout.step()
	expect(outside.TextBounds):toEqual(ui.library.Vector2.new(27, 14))
	expect(row.AbsoluteSize):toEqual(ui.library.Vector2.new(300, 40))
	expect(canvas.AbsoluteSize):toEqual(ui.library.Vector2.new(90, 90))
	for _, object in { free, after, grown, inner, item } do
		refuses(object, boxes, REFUSAL)
	end
	refuses(list, { "AbsoluteContentSize" }, REFUSAL)
	refuses(canvas, { "AbsoluteCanvasSize", "AbsoluteWindowSize" }, REFUSAL)
end)

it("publishes a withheld size again once its text is known, and tells its listeners", function(_, caseContext)
	local ui = mounted(caseContext)
	local automatic = ui.library.Enum.AutomaticSize
	local row = ui.add("Frame", ui.screen, { Size = ui.library.UDim2.fromOffset(300, 40) })
	ui.add("UIListLayout", row, {})
	local label = ui.add("TextLabel", row, { Text = "Hello", AutomaticSize = automatic.XY })
	local after = ui.add("Frame", row, { Size = ui.library.UDim2.fromOffset(10, 10) })
	local changes = 0
	ui.env.connect(label:GetPropertyChangedSignal "AbsoluteSize", function()
		changes += 1
	end)
	ui.layout.step()
	local size, position = label.AbsoluteSize, after.AbsolutePosition
	expect(size):toEqual(ui.library.Vector2.new(27, 14))
	expect(changes):toBe(1)
	label.Text = UNKNOWN
	ui.layout.step()
	ui.layout.step()
	expect(changes):toBe(2)
	refuses(label, { "AbsoluteSize" }, REFUSAL)
	refuses(assert(label:Clone()), { "AbsoluteSize" }, REFUSAL)
	refuses(after, { "AbsolutePosition" }, REFUSAL)
	label.Text = "Hello"
	ui.layout.step()
	expect(changes):toBe(3)
	expect(label.AbsoluteSize):toEqual(size)
	expect(after.AbsolutePosition):toEqual(position)
end)

it("asks for a withheld box in a hit test only where it can decide the answer", function(_, caseContext)
	local ui = mounted(caseContext)
	local size, automatic = ui.library.UDim2.fromOffset, ui.library.Enum.AutomaticSize
	local button = ui.add("TextButton", ui.screen, { Name = "Button", Size = size(50, 20), Text = "" })
	local clipped = ui.add("Frame", ui.screen, {
		Size = size(100, 100),
		Position = size(200, 0),
		ClipsDescendants = true,
	})
	local unknown = ui.add("TextLabel", clipped, { Text = UNKNOWN, AutomaticSize = automatic.X })
	ui.layout.step()
	local function hits(x: number, candidates: { Roblox.Instance }?): { Roblox.Instance }
		return ui.layout.objectsAtPosition(ui.screen, x, 10, candidates)
	end
	expect(hits(10)[1]):toBe(button)
	expect(hits(210, { clipped })[1]):toBe(clipped)
	expect(function()
		hits(210)
	end):toThrow(REFUSAL)
	unknown.Parent = ui.screen
	ui.layout.step()
	expect(hits(10, { button })[1]):toBe(button)
	expect(function()
		hits(10)
	end):toThrow(REFUSAL)
end)

it("lays out every object class with a relative width in a parent that sizes itself", function(_, caseContext)
	local ui = mounted(caseContext)
	local scale, automatic = ui.library.UDim2.fromScale, ui.library.Enum.AutomaticSize
	local classes = { "Frame", "ScrollingFrame", "CanvasGroup", "ImageLabel", "ImageButton", "TextLabel", "TextButton" }
	local children: { Roblox.Instance } = {}
	for _, className in classes do
		for _, growth in { automatic.None, automatic.X, automatic.Y, automatic.XY } do
			local parent = ui.add("Frame", ui.screen, { AutomaticSize = automatic.X })
			table.insert(children, ui.add(className, parent, { AutomaticSize = growth, Size = scale(1, 0) }))
		end
	end
	ui.layout.step()
	for _, child in children do
		expect(child.AbsolutePosition):toEqual(ui.library.Vector2.new(0, 0))
	end
end)

it("keeps the layout of a screen that holds a scrolling frame of negative height", function(_, caseContext)
	local ui = mounted(caseContext)
	local size = ui.library.UDim2.fromOffset
	local panel = ui.add("Frame", ui.screen, { Size = size(100, 10) })
	local scroller = ui.add("ScrollingFrame", panel, { Size = ui.library.UDim2.new(1, 0, 1, -40) })
	local beside = ui.add("Frame", ui.screen, { Size = size(30, 20) })
	ui.layout.step()
	expect(scroller.AbsoluteSize):toEqual(ui.library.Vector2.new(100, -30))
	for _, property in { "AbsoluteWindowSize", "AbsoluteCanvasSize", "CanvasPosition" } do
		expect(scroller[property] ~= nil):toBe(true)
	end
	expect(beside.AbsoluteSize):toEqual(ui.library.Vector2.new(30, 20))
end)

return nil
