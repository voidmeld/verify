--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it, expect = Test.it, Test.expect

local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local probe = require "./fixtures/ui-rich-text-raster"

local function replace(source: string, from: string, to: string): string
	local first, last = source:find(from, 1, true)
	assert(first ~= nil and last ~= nil, "the probe declares " .. from)
	return source:sub(1, first - 1) .. to .. source:sub(last + 1)
end

local function run(own: (() -> ...unknown) -> (), source: string): (boolean, { string }, number)
	local roots: { Roblox.Instance } = {}
	local bridge = Lute.fixture.bridge(nil, { layout = Client.layout(roots) })
	own(bridge.close)
	local engine = bridge.placeEngine()
	local runtime = Client.runtime(own, bridge, engine, "Text")
	Client.mount(roots, runtime)
	local complete = Client.run(own, bridge, runtime, "ui-rich-text-raster", 4800, { source })
	return complete, bridge.environment.scheduler.failures, #engine.diagnostics
end

it("rich text preserves native raster bounds, line spacing and the missing-family fallback", function(own)
	local complete, failures, diagnostics = run(own, probe)
	expect(diagnostics):toBe(0)
	expect(failures):toEqual {}
	expect(complete):toBe(true)
end)

it("a different missing-family fallback reports the measurement and the faces that agree", function(own)
	local source = replace(probe, 'Heavy = "Heavy"', 'Heavy = "Regular"')
	source = replace(source, '{"SourceSansPro", "BuilderSans", "Arimo"}', '{"SourceSansPro", "BuilderSans"}')
	source = replace(
		source,
		'{"Thin", "ExtraLight", "Light", "Regular", "Medium", "SemiBold", "Bold", "ExtraBold", "Heavy"}',
		'{"Regular", "SemiBold", "Bold", "Heavy"}'
	)
	local complete, failures = run(own, source)
	expect(complete):toBe(false)
	expect(#failures):toBe(1)
	local message = failures[1]
	expect(message):toContain "the missing GUI family uses SourceSansPro/Regular metrics Heavy/7/40/false/false: measured "
	expect(message):toContain "; probed faces that agreed within the probe window: Regular = SourceSansPro/Regular; Bold = SourceSansPro/Bold; Heavy = SourceSansPro/Heavy\n"
end)

return nil
