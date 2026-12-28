--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it, expect = Test.it, Test.expect

local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local probe = require "./fixtures/ui-style-selectors"

it("pseudo-instance selectors with hyphenated tags keep physical components independent", function(own)
	local bridge = Lute.fixture.bridge(nil, { ui = { measureBounds = false, measureText = false } })
	own(bridge.close)
	local globals: { [string]: unknown } = {
		env = bridge.environment,
		ui = assert(bridge.ui),
		UDim = Roblox.datatypes.UDim,
		TweenInfo = Roblox.datatypes.TweenInfo,
	}
	local complete = Lute.chunk.load(
		[==[
local root = env.createInstance "ScreenGui"
local sheet = env.createInstance "StyleSheet"
local link = env.createInstance("StyleLink", { StyleSheet = sheet, Parent = root })
local frame = env.createInstance("Frame", { Parent = root })
frame:AddTag "rounded-track"
local rule = env.createInstance("StyleRule", { Selector = ".rounded-track::UICorner", Parent = sheet })
local radius = UDim.new(0, 12)
rule:SetProperty("CornerRadius", radius)
local function pseudo()
	return frame:GetStyled("CornerRadius", "::UICorner")
end
assert(pseudo() == radius)
rule:SetPropertyTransition("CornerRadius", TweenInfo.new(0.2))
assert(pseudo() == radius)
local wider = UDim.new(0, 20)
rule:SetProperty("CornerRadius", wider)
env.step(0.1)
local midway = pseudo()
assert(midway.Offset > 12 and midway.Offset < 20)
env.step(0.2)
assert(pseudo() == wider)
rule:SetPropertyTransition("CornerRadius", TweenInfo.new(0))
rule:SetProperty("CornerRadius", radius)
assert(pseudo() == radius)
rule:SetPropertyTransition("CornerRadius", nil)
assert(ui.component(frame, "UICorner", "CornerRadius") == radius)
assert(#frame:GetChildren() == 0)
local physical = env.createInstance("UICorner", { Parent = frame })
local fallback = env.defaultPropertyOf(physical, "CornerRadius")
assert(pseudo() == radius)
assert(ui.styled(physical, "CornerRadius") == fallback)
assert(ui.component(frame, "UICorner", "CornerRadius") == fallback)
frame:RemoveTag "rounded-track"
assert(pcall(pseudo) == false)
assert(physical.Parent == frame)
assert(ui.styled(physical, "CornerRadius") == fallback)
physical:Destroy()
assert(ui.component(frame, "UICorner", "CornerRadius") == nil)
frame:AddTag "rounded-track"
assert(pseudo() == radius)
rule.Selector = ".other-track::UICorner"
assert(pcall(pseudo) == false)
rule.Selector = ".rounded-track::UICorner"
assert(pseudo() == radius)
link.StyleSheet = nil
assert(pcall(pseudo) == false)
link.StyleSheet = sheet
assert(pseudo() == radius)
rule:Destroy()
assert(pcall(pseudo) == false)
assert(#frame:GetChildren() == 0)
return true
]==],
		{ environment = globals }
	)()
	expect(complete):toBe(true)
end)

it(
	"style hierarchy and phantom resolution matches the same native conformance assertions",
	Client.matches(
		"Grid",
		"ui-style-selectors",
		240,
		{ probe },
		{ ui = { measureBounds = false, measureText = false } }
	)
)

return nil
