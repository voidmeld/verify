--!strict
--!nolint LocalUnused

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local Lute = require "../src/lute"

local complete = [=[
local screen = Instance.new("ScreenGui")
screen.Parent = game.Players.LocalPlayer.PlayerGui
local row = Instance.new("Frame")
row.Size, row.Parent = UDim2.fromOffset(330, 215), screen
local card = Instance.new("Frame")
card.Size, card.AutomaticSize, card.Parent = UDim2.fromScale(1, 0), Enum.AutomaticSize.Y, row
local body = Instance.new("Frame")
body.Size, body.AutomaticSize, body.Parent = UDim2.fromScale(1, 0), Enum.AutomaticSize.Y, card
local art = Instance.new("Frame")
art.Size, art.Parent = UDim2.new(1, 0, 0, 100000), body
local shape = Instance.new("UIAspectRatioConstraint")
shape.AspectRatio, shape.Parent = 330 / 214.625, art
local floor = Instance.new("UISizeConstraint")
floor.Parent = body
local writes, torn = 0, 0
local function follow()
	if card.AbsoluteSize.Y ~= body.AbsoluteSize.Y then torn += 1 end
	local room = math.floor(row.AbsoluteSize.Y - (card.AbsoluteSize.Y - body.AbsoluteSize.Y))
	if floor.MinSize.Y ~= room then
		writes += 1
		floor.MinSize = Vector2.new(0, room)
	end
end
card:GetPropertyChangedSignal("AbsoluteSize"):Connect(follow)
body:GetPropertyChangedSignal("AbsoluteSize"):Connect(follow)
task.wait(); task.wait()
assert(torn == 0, `{torn} handlers saw the card without its body`)
assert(writes == 1, `the floor was written {writes} times`)
assert(card.AbsoluteSize.Y == 215 and body.AbsoluteSize.Y == 215, tostring(card.AbsoluteSize))
screen:Destroy()
return true
]=]

local endless = [=[
local screen = Instance.new("ScreenGui")
screen.Parent = game.Players.LocalPlayer.PlayerGui
local box = Instance.new("Frame")
box.Size, box.Parent = UDim2.fromOffset(100, 20), screen
local changes = 0
box:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
	changes += 1
	box.Size = UDim2.fromOffset(100, if box.AbsoluteSize.Y == 20 then 21 else 20)
end)
box.Size = UDim2.fromOffset(100, 21)
task.wait()
local first = changes
assert(first > 0 and first < 1000, `{first} changes in the first frame`)
task.wait()
assert(changes > first and changes < 2000, `{changes} changes after the second frame`)
local height = box.AbsoluteSize.Y
assert(height == 20 or height == 21, tostring(height))
screen:Destroy()
return true
]=]

local function runs(own: (() -> ()) -> (), source: string)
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
		client = { name = "Settling", userId = 1, viewport = { x = 800, y = 600 } },
		beforeRender = assert(bridge.layout).step,
	})
	own(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	table.insert(roots, assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui"))
	local finished = false
	local scheduler = bridge.environment.scheduler
	local thread = scheduler.spawnTagged({ context = "client", source = "ui-layout-settling" }, function()
		finished = Lute.chunk.load(source, { environment = runtime.globals })() == true
	end)
	own(function()
		scheduler.cancel(thread)
	end)
	for _ = 1, 30 do
		if finished or #scheduler.failures > 0 then
			break
		end
		runtime.step(1 / 60)
	end
	expect(scheduler.failures):toEqual {}
	expect(engine.diagnostics):toEqual {}
	expect(finished):toBe(true)
end

it("a handler sees every size of one layout pass", function(own)
	runs(own, complete)
end)

it("a layout that a handler changes on every pass ends and goes on in the next frame", function(own)
	runs(own, endless)
end)

return nil
