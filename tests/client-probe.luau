--!strict

local Test = require "./harness"
local Brief = require "./brief"
local Bdd = require "../src/bdd"
local Lute = require "../src/lute"
local PlaceRuntime = require "../src/roblox/place-runtime"
local Roblox = require "../src/roblox"
local UiFakes = require "../src/roblox/ui-fakes"

export type Options = { ui: UiFakes.Options?, input: boolean?, manualFrames: boolean? }

local function layout(roots: { Roblox.Instance }, width: number?, height: number?): Roblox.UiLayoutOptions
	return { roots = Brief.constant(roots), viewport = Brief.constant { X = width or 800, Y = height or 600 } }
end

local function runtime(
	own: Bdd.Own,
	bridge: Roblox.FixtureBridge,
	engine: Roblox.PlaceRuntimeEngine,
	client: string | PlaceRuntime.Client
): Roblox.PlaceRuntime
	local created = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = {} }, {
		aliases = {},
		cache = Roblox.createPlaceCache(Lute.fixture.host),
		host = Lute.fixture.host,
		client = if type(client) == "string"
			then { name = client, userId = 1, viewport = { x = 800, y = 600 } }
			else client,
		beforeRender = if bridge.layout then bridge.layout.step else nil,
	})
	own(function()
		for index = #created.closeHandlers, 1, -1 do
			created.closeHandlers[index]()
		end
	end)
	return created
end

local function mount(roots: { Roblox.Instance }, created: Roblox.PlaceRuntime): Roblox.Instance
	local playerGui = assert(assert(created.localPlayer):FindFirstChild "PlayerGui")
	table.insert(roots, playerGui)
	return playerGui
end

local function input(
	own: Bdd.Own,
	bridge: Roblox.FixtureBridge,
	engine: Roblox.PlaceRuntimeEngine,
	playerGui: Roblox.Instance
)
	local simulated = Roblox.inputHost.simulated(bridge.environment, {
		playerGui = playerGui,
		inputService = engine.service "UserInputService",
		layout = assert(bridge.layout),
		inset = Brief.constant { X = 0, Y = 0 },
		library = Roblox.reflectionSnapshot.library(Lute.fixture.load()),
		activationWindowSeconds = 0.5,
		read = assert(bridge.ui).styled,
	})
	own(simulated.close)
	return simulated
end

local function run(
	own: Bdd.Own,
	bridge: Roblox.FixtureBridge,
	created: Roblox.PlaceRuntime,
	name: string,
	frames: number,
	sources: { string }
): boolean
	local complete = false
	local scheduler = bridge.environment.scheduler
	local thread = scheduler.spawnTagged({ context = "client", source = name }, function()
		for _, source in sources do
			if Lute.chunk.load(source, { environment = created.globals })() ~= true then
				return
			end
		end
		complete = true
	end)
	own(function()
		scheduler.cancel(thread)
	end)
	for _ = 1, frames do
		if complete or #scheduler.failures > 0 then
			break
		end
		created.step(1 / 60)
	end
	return complete
end

local function matches(client: string, name: string, frames: number, sources: { string }, options: Options?): Test.Body
	local settings: Options = options or {}
	return function(own)
		local roots: { Roblox.Instance } = {}
		local geometry = layout(roots)
		geometry.manualFrames = settings.manualFrames
		local bridge = Lute.fixture.bridge(nil, { ui = settings.ui, layout = geometry })
		own(bridge.close)
		local engine = bridge.placeEngine()
		local created = runtime(own, bridge, engine, client)
		local playerGui = mount(roots, created)
		if settings.input then
			input(own, bridge, engine, playerGui)
		end
		local complete = run(own, bridge, created, name, frames, sources)
		Test.expect(bridge.environment.scheduler.failures):toEqual {}
		Test.expect(engine.diagnostics):toEqual {}
		Test.expect(complete):toBe(true)
	end
end

return { layout = layout, runtime = runtime, mount = mount, input = input, run = run, matches = matches }
