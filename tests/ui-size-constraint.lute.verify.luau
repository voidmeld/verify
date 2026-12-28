--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local probe = require "./fixtures/ui-size-constraint"

Test.it(
	"size constraints choose the parent axis and preserve position, scale and limits",
	Client.matches("Layout", "ui-size-constraint", 120, { probe })
)

Test.it("cross-axis relative children under automatic parents refuse before publication", function(own)
	local roots: { Roblox.Instance } = {}
	local bridge = Lute.fixture.bridge(nil, { layout = Client.layout(roots) })
	own(bridge.close)
	local env = bridge.environment
	local parent = env.createInstance "Frame"
	parent.Size, parent.AutomaticSize =
		Roblox.datatypes.UDim2.fromOffset(100, 100), Roblox.datatypes.Enum.AutomaticSize.XY
	local child = env.createInstance "Frame"
	child.SizeConstraint, child.Size, child.Parent =
		Roblox.datatypes.Enum.SizeConstraint.RelativeXX, Roblox.datatypes.UDim2.fromScale(0.5, 0.5), parent
	table.insert(roots, parent)
	Test.expect(function()
		assert(bridge.layout).step()
	end):toThrow "SizeConstraint under automatic size"
	Test.expect(env.propertyOf(parent, "AbsoluteSize")):toBe(Roblox.datatypes.Vector2.zero)
	Test.expect(env.propertyOf(child, "AbsoluteSize")):toBe(Roblox.datatypes.Vector2.zero)
end)

return nil
