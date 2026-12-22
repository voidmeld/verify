--!strict
--!nolint LocalUnused

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local Lute = require "../src/lute"
local probe = require "./fixtures/ui-rich-text-raster"

local function replace(source: string, from: string, to: string): string
	local first, last = source:find(from, 1, true)
	assert(first ~= nil and last ~= nil, "the probe declares " .. from)
	return source:sub(1, first - 1) .. to .. source:sub(last + 1)
end

local function run(own: (() -> ()) -> (), source: string): (boolean, { string }, number)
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
	local thread = scheduler.spawnTagged({ context = "client", source = "ui-rich-text-raster" }, function()
		complete = Lute.chunk.load(source, { environment = runtime.globals })() == true
	end)
	own(function()
		scheduler.cancel(thread)
	end)
	for _ = 1, 4800 do
		if complete or #scheduler.failures > 0 then
			break
		end
		runtime.step(1 / 60)
	end
	return complete, scheduler.failures, #engine.diagnostics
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
