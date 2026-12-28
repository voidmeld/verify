--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it, expect = Test.it, Test.expect

local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local probes = { require "./fixtures/ui-text-scale-properties", require "./fixtures/ui-render-layout" }

it("layout property changes match native conformance assertions", function(own)
	local roots: { Roblox.Instance } = {}
	local bridge = Lute.fixture.bridge(nil, { layout = Client.layout(roots) })
	own(bridge.close)
	local engine = bridge.placeEngine()
	local runtime = Client.runtime(own, bridge, engine, "Layout")
	Client.mount(roots, runtime)
	local complete = Client.run(own, bridge, runtime, "ui-layout-boundaries", 600, probes)
	expect(engine.diagnostics):toEqual {}
	expect(bridge.environment.scheduler.failures):toEqual {}
	expect(complete):toBe(true)
end)

return nil
