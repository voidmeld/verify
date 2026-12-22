--!strict
--!nolint LocalUnused

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Core = require "../src/core"
local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local probe = require "./fixtures/ui-text-layout"

local function mountProbe(caseContext: Core.Context, source: string): (boolean, { string })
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
	local engine = bridge.placeEngine()
	local runtime = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = {} }, {
		aliases = {},
		cache = Roblox.createPlaceCache(Lute.fixture.host),
		host = Lute.fixture.host,
		client = { name = "Text", userId = 1, viewport = { x = 800, y = 600 } },
		beforeRender = assert(bridge.layout).step,
	})
	caseContext:defer(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	table.insert(roots, assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui"))
	local complete = false
	local scheduler = bridge.environment.scheduler
	local thread = scheduler.spawnTagged({ context = "client", source = "ui-text-layout" }, function()
		complete = Lute.chunk.load(source, { environment = runtime.globals })() == true
	end)
	caseContext:defer(function()
		scheduler.cancel(thread)
	end)
	for _ = 1, 240 do
		if complete or #scheduler.failures > 0 then
			break
		end
		local stepped = table.pack(pcall(runtime.step, 1 / 60))
		if not stepped[1] then
			return false, { tostring(stepped[2]) }
		end
	end
	local messages: { string } = {}
	for _, failure in scheduler.failures do
		table.insert(messages, tostring(failure))
	end
	return complete, messages
end

it("scaled text grows along automatic axes and respects avatar size constraints", function(_, caseContext)
	local complete, messages = mountProbe(caseContext, require "./fixtures/ui-scaled-automatic-text")
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("oversized words wrap across glyph boundaries", function(_, caseContext)
	local complete, messages = mountProbe(caseContext, require "./fixtures/ui-word-wrap")
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("automatic text includes its padding when a child uses a relative position", function(_, caseContext)
	local complete, messages = mountProbe(
		caseContext,
		[=[
		local screen = Instance.new("ScreenGui")
		screen.Parent = game.Players.LocalPlayer.PlayerGui
		for _, automatic in {"X", "Y", "XY"} do
			for _, relative in {false, true} do
				local label = Instance.new("TextLabel")
				label.FontFace, label.TextSize = Font.new("rbxasset://fonts/families/BuilderSans.json"), 18
				label.Text, label.AutomaticSize = "Enable choices", Enum.AutomaticSize[automatic]
				label.Size = UDim2.fromOffset(if automatic == "Y" then 180 else 0, if automatic == "X" then 80 else 0)
				label.Parent = screen
				local padding = Instance.new("UIPadding")
				padding.PaddingLeft, padding.PaddingRight = UDim.new(0, 46), UDim.new(0, 3)
				padding.PaddingTop, padding.PaddingBottom = UDim.new(0, 4), UDim.new(0, 6)
				padding.Parent = label
				if relative then
					local child = Instance.new("Frame")
					child.Size, child.Position = UDim2.fromOffset(10, 10), UDim2.fromScale(0, 0.5)
					child.AnchorPoint, child.Parent = Vector2.new(0, 0.5), label
				end
				task.wait(0.05)
				local text = label.TextBounds
				local expectedX = if automatic == "Y" then 180 else text.X + 49
				local expectedY = if automatic == "X" then 80 else text.Y + 10
				assert(math.abs(label.AbsoluteSize.X - expectedX) < 0.001, "padded automatic width " .. automatic)
				assert(math.abs(label.AbsoluteSize.Y - expectedY) < 0.001, "padded automatic height " .. automatic)
				assert(label.TextFits, "text fits its padded automatic box " .. automatic)
				label:Destroy()
			end
		end
		screen:Destroy()
		return true
	]=]
	)
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("automatic text grows past the room that its parent has left", function(_, caseContext)
	local complete, messages = mountProbe(
		caseContext,
		[=[
		local screen = Instance.new("ScreenGui")
		screen.Parent = game.Players.LocalPlayer.PlayerGui
		local header = Instance.new("Frame")
		header.Size, header.Parent = UDim2.fromOffset(400, 44), screen
		local function label(wrapped, automatic, size)
			local made = Instance.new("TextLabel")
			made.FontFace, made.TextSize = Font.new("rbxasset://fonts/families/BuilderSans.json"), 16
			made.Text, made.TextWrapped, made.AutomaticSize = "Title", wrapped, Enum.AutomaticSize[automatic]
			made.Position, made.Size, made.Parent = UDim2.fromOffset(0, 8), size, header
			return made
		end
		local wrapped, line = label(true, "Y", UDim2.fromScale(1, 0)), label(false, "XY", UDim2.new())
		task.wait(0.05)
		assert(wrapped.AbsoluteSize.Y == 16 and wrapped.TextFits, "one line " .. tostring(wrapped.AbsoluteSize))
		local long = string.rep("inspect the route and confirm the crossing ", 6)
		wrapped.Text, line.Text = long, long
		task.wait(0.05)
		assert(wrapped.AbsoluteSize.Y > 44 and wrapped.AbsoluteSize.Y == wrapped.TextBounds.Y, "wrapped height " .. tostring(wrapped.AbsoluteSize))
		assert(line.AbsoluteSize.X > 400 and line.AbsoluteSize.X == line.TextBounds.X, "line width " .. tostring(line.AbsoluteSize))
		assert(wrapped.TextFits and line.TextFits, "grown text fits")
		local limit = Instance.new("UISizeConstraint")
		limit.MaxSize, limit.Parent = Vector2.new(400, 20), wrapped
		task.wait(0.05)
		assert(wrapped.AbsoluteSize.Y <= 20 and not wrapped.TextFits, "limited height " .. tostring(wrapped.AbsoluteSize))
		local body = Instance.new("Frame")
		body.AutomaticSize, body.Parent = Enum.AutomaticSize.XY, screen
		local widest = Instance.new("UISizeConstraint")
		widest.MaxSize, widest.Parent = Vector2.new(324, 600), body
		local flow = Instance.new("Frame")
		flow.AutomaticSize, flow.Parent = Enum.AutomaticSize.XY, body
		Instance.new("UIListLayout").Parent = flow
		local copy = label(true, "Y", UDim2.fromScale(1, 0))
		copy.Text, copy.Position, copy.Parent = long, UDim2.new(), flow
		task.wait(0.05)
		assert(copy.AbsoluteSize.X <= 324 and copy.AbsoluteSize.Y > 16, "width from the constraint above " .. tostring(copy.AbsoluteSize))
		screen:Destroy()
		return true
	]=]
	)
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("truncation accepts exact and fractional width boundaries", function(_, caseContext)
	local complete, messages = mountProbe(caseContext, require "./fixtures/ui-truncation-boundary")
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("refuses scaled and cut-off text whose size is not known", function(_, caseContext)
	local cases: { [string]: string } = {
		["TextScaled with RichText and AutomaticSize"] = [=[
			label.RichText, label.AutomaticSize = true, Enum.AutomaticSize.Y
		]=],
		["TextScaled with AutomaticSize in a parent with less room than its own size"] = [=[
			label.AutomaticSize, label.Size = Enum.AutomaticSize.X, UDim2.fromOffset(400, 40)
		]=],
		["TextScaled with RichText that still fits at size 100"] = [=[
			label.RichText, label.Text, label.Size = true, "I", UDim2.fromOffset(280, 280)
		]=],
		["TextScaled with TextTruncate on text that does not fit at its smallest size"] = [=[
			label.TextTruncate, label.Size = Enum.TextTruncate.AtEnd, UDim2.fromOffset(6, 6)
			local limit = Instance.new("UITextSizeConstraint")
			limit.MinTextSize, limit.Parent = 12, label
		]=],
		["TextTruncate SplitWord in a TextBox on text that does not fit"] = [=[
			label = Instance.new("TextBox")
			label.FontFace, label.Text = Font.new("rbxasset://fonts/families/BuilderSans.json"), "Write something nice"
			label.TextTruncate, label.TextSize, label.Size = Enum.TextTruncate.SplitWord, 16, UDim2.fromOffset(70, 40)
		]=],
		["RichText with TextWrapped in a width that is not a whole number of pixels"] = [=[
			label.TextScaled, label.TextWrapped, label.RichText = false, true, true
			label.FontFace, label.TextSize = Font.new("rbxasset://fonts/families/Fondamento.json"), 36
			label.Text, label.Size = "<b>Kettle:</b>WAIT FOR ME", UDim2.fromOffset(210, 400)
			local scale = Instance.new("UIScale")
			scale.Scale, scale.Parent = 0.75, parent
		]=],
		["TextTruncate SplitWord with LineHeight on a word wider than the label"] = [=[
			label.TextScaled, label.TextWrapped = false, true
			label.FontFace = Font.new("rbxasset://fonts/families/BuilderSans.json", Enum.FontWeight.Bold)
			label.Text, label.TextSize, label.LineHeight = "• Fixed the elevator", 18, 1.25
			label.TextTruncate, label.Size = Enum.TextTruncate.SplitWord, UDim2.fromOffset(37, 47)
		]=],
		["TextTruncate with RichText and TextWrapped on text that does not fit"] = [=[
			label.TextScaled, label.TextWrapped, label.RichText = false, true, true
			label.TextTruncate, label.TextSize, label.Size = Enum.TextTruncate.AtEnd, 16, UDim2.fromOffset(60, 20)
		]=],
	}
	for message, change in cases do
		local complete, messages = mountProbe(caseContext, [=[
				local screen = Instance.new("ScreenGui")
				local parent, label = Instance.new("Frame"), Instance.new("TextLabel")
				parent.Size, parent.Parent = UDim2.fromOffset(300, 300), screen
				label.FontFace, label.Text = Font.new("rbxasset://fonts/families/BuilderSans.json"), "Choose a driver"
				label.TextScaled, label.Size = true, UDim2.fromOffset(120, 40)
			]=] .. change .. [=[
				label.Parent = parent
				screen.Parent = game.Players.LocalPlayer.PlayerGui
				task.wait(0.05)
				return label.TextBounds ~= nil
			]=])
		expect({ message, complete }):toEqual { message, false }
		expect(table.concat(messages, "\n")):toContain(message)
	end
end)

it("measures only bundled font faces and rejects others", function(_, caseContext)
	local complete, messages = mountProbe(
		caseContext,
		[=[
			local p = Instance.new("GetTextBoundsParams")
			p.Text, p.Size, p.Width = "Hello", 14, 100000
			p.Font = Font.new("rbxasset://fonts/families/SourceSansPro.json", Enum.FontWeight.Bold)
			assert(game.TextService:GetTextBoundsAsync(p).X > 0, "bundled face measures")
			p.Font = Font.new("rbxasset://fonts/families/NoSuchFace.json")
			local ok, failure = pcall(function()
				return game.TextService:GetTextBoundsAsync(p)
			end)
			assert(not ok and tostring(failure):find("unsupported_text_metrics", 1, true), "unknown face is rejected")
			return true
		]=]
	)
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("scaled text uses physical bounds beneath UIScale", function(_, caseContext)
	local complete, messages = mountProbe(caseContext, require "./fixtures/ui-scaled-text")
	expect(table.concat(messages, "\n")):toBe ""
	expect(complete):toBe(true)
end)

it("rich text with tags that change metrics is refused", function(_, caseContext)
	for _, row in
		{
			{ '<font size="24">Save</font> changes', "<font size>" },
			{ "<i>Save</i> changes", "<i>" },
		}
	do
		local complete, messages = mountProbe(
			caseContext,
			string.format(
				[[
						local screen = Instance.new("ScreenGui")
						screen.Parent = game.Players.LocalPlayer.PlayerGui
						local label = Instance.new("TextLabel")
						label.FontFace, label.TextSize = Font.new("rbxasset://fonts/families/BuilderSans.json"), 18
						label.RichText, label.Text = true, %q
						label.Size, label.Parent = UDim2.fromOffset(400, 40), screen
						task.wait(0.05)
						return label.TextBounds ~= nil
					]],
				row[1]
			)
		)
		expect(complete):toBe(false)
		expect(table.concat(messages, "\n")):toContain("unsupported_text_metrics: RichText " .. row[2])
	end
end)

it("text layout matches the same native conformance assertions", function(own)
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
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	local runtime = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = {} }, {
		aliases = {},
		cache = Roblox.createPlaceCache(Lute.fixture.host),
		host = Lute.fixture.host,
		client = { name = "Text", userId = 1, viewport = { x = 800, y = 600 } },
		beforeRender = assert(bridge.layout).step,
	})
	own(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	table.insert(roots, assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui"))
	local complete = false
	local scheduler = bridge.environment.scheduler
	local thread = scheduler.spawnTagged({ context = "client", source = "ui-text-layout" }, function()
		complete = Lute.chunk.load(probe, { environment = runtime.globals })() == true
	end)
	own(function()
		scheduler.cancel(thread)
	end)
	for _ = 1, 240 do
		if complete or #scheduler.failures > 0 then
			break
		end
		runtime.step(1 / 60)
	end
	expect(engine.diagnostics):toEqual {}
	expect(complete):toBe(true)
end)

return nil
