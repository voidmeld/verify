--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local boot = require "./booted-place"

local Profiles = Roblox.deviceProfiles
local Viewport = Lute.scenario.viewport

local SIZES: { [string]: { number } } = {
	console = { 1920, 1080 },
	desktop = { 1920, 1080 },
	phone_landscape = { 750, 390 },
	phone_portrait = { 390, 763 },
	tablet_landscape = { 1180, 820 },
	tablet_portrait = { 820, 1180 },
}

describe("named device profiles", function()
	it("names captured simulator devices and refuses unknown names with the list", function()
		expect(Profiles.NAMES):toEqual {
			"console",
			"desktop",
			"phone_landscape",
			"phone_portrait",
			"tablet_landscape",
			"tablet_portrait",
		}
		expect(Viewport.PROFILES):toBe(Profiles.NAMES)
		for name, size in SIZES do
			local profile = Profiles.get(name)
			expect({ profile.width, profile.height }):toEqual(size)
		end
		local phone, console = Profiles.get "phone_portrait", Profiles.get "console"
		expect({ phone.device, phone.orientation, phone.preferredInput, phone.touch }):toEqual {
			"iphone_14",
			"Portrait",
			"Touch",
			true,
		}
		expect({ console.device, console.orientation, console.tenFoot, console.gamepad }):toEqual {
			"xbox",
			nil,
			true,
			true,
		}
		local ok, reason: unknown = pcall(Profiles.get, "tablet")
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "console, desktop, phone_landscape, phone_portrait, tablet_landscape, tablet_portrait"
	end)

	it("applies a profile to the simulated device service of a booted place", function(own)
		local view = boot(own)
		local engine = view.engine
		local camera = assert(engine.service("Workspace"):FindFirstChildOfClass "Camera")
		local input, gui = engine.service "UserInputService", engine.service "GuiService"
		for _, name in Profiles.NAMES do
			local profile = Profiles.apply(engine, name)
			local device = view.runtime.device()
			expect(device.id):toBe(profile.device)
			expect(device.viewport):toEqual(SIZES[name])
			expect(camera.ViewportSize):toBe(engine.datatypes.Vector2.new(SIZES[name][1], SIZES[name][2]))
			expect(input.TouchEnabled):toBe(profile.touch)
			expect(input.PreferredInput):toBe(engine.datatypes.Enum.PreferredInput[profile.preferredInput])
			expect(engine.environment.method(gui, "IsTenFootInterface")(gui)):toBe(profile.tenFoot)
		end
		expect(view.runtime.device().orientation):toBe "Portrait"
	end)

	it("configures the standalone device fakes from the same facts", function()
		local bridge = Lute.fixture.bridge()
		local engine = bridge.placeEngine()
		local types = engine.datatypes
		local options = Profiles.fakes("phone_landscape", types)
		Roblox.deviceFakes.configure(engine, options)
		local input, gui = engine.service "UserInputService", engine.service "GuiService"
		expect(input.TouchEnabled):toBe(true)
		expect(input.PreferredInput):toBe(types.Enum.PreferredInput.Touch)
		expect(gui.TopbarInset):toBe(types.Rect.new(164, 0, 750, 58))
		expect(options.topLeft):toBe(types.Vector2.new(0, 58))
		bridge.close()
	end)

	it("gives Studio the size that the simulated engine holds for every profile", function()
		expect(Viewport.profile "desktop"):toEqual {
			name = "desktop",
			device = "hd_1080",
			width = 1920,
			height = 1080,
			scalingMode = "ActualResolution",
		}
		expect(Viewport.profile "phone_landscape"):toEqual {
			name = "phone_landscape",
			device = "iphone_14",
			width = 750,
			height = 390,
			orientation = "LandscapeLeft",
			scalingMode = "ActualResolution",
			deviceResolution = true,
		}
		for _, name in Profiles.NAMES do
			local view, named = Viewport.profile(name), Profiles.get(name)
			expect({ view.width, view.height }):toEqual { named.width, named.height }
			local source = Viewport.source(view)
			local requested = string.match(source, "SetResolutionAsync%((%d+, %d+)%)")
			if view.deviceResolution then
				expect(requested):toBe(nil)
			else
				expect(requested):toBe(("%d, %d"):format(named.width, named.height))
			end
			expect(source):toContain(
				("ViewportSize.X == %d and camera.ViewportSize.Y == %d"):format(named.width, named.height)
			)
			expect(Viewport.check(view)):toContain(("size.X == %d and size.Y == %d"):format(named.width, named.height))
			expect(Viewport.marker(view)):toBe(("viewport|%s|%dx%d"):format(name, named.width, named.height))
		end

		local view = Viewport.profile "phone_portrait"
		expect(Viewport.source(view)):toContain 'SetOrientationAsync(Enum.ScreenOrientation["Portrait"])'
		view.requestWidth = 391
		expect((pcall(Viewport.source, view))):toBe(false)
		view.requestWidth, view.deviceResolution = nil, nil
		expect(Viewport.source(view)):toContain "SetResolutionAsync(763, 390)"
		view.requestWidth, view.requestHeight = 844, 390
		expect(Viewport.source(view)):toContain "SetResolutionAsync(844, 390)"
	end)

	it("names the simulated device while one is set and default after it stops", function(own)
		local bridge = Lute.fixture.bridge()
		own(function()
			bridge.close()
		end)
		local engine = bridge.placeEngine()
		local runtime = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = {} }, {
			aliases = {},
			cache = Roblox.createPlaceCache(Lute.fixture.host),
			host = Lute.fixture.host,
			client = { name = "Device", userId = 1, viewport = { x = 800, y = 600 } },
		})
		own(function()
			for index = #runtime.closeHandlers, 1, -1 do
				runtime.closeHandlers[index]()
			end
		end)
		local simulator = engine.service "StudioDeviceSimulatorService"
		local method = engine.environment.method
		local function active(): unknown
			local id = method(simulator, "GetDeviceAsync")(simulator)
			return id
		end
		expect(active()):toBe "default"
		method(simulator, "SetDeviceAsync")(simulator, "xbox")
		expect(active()):toBe "xbox"
		method(simulator, "SetDeviceAsync")(simulator, "iphone_14")
		expect(active()):toBe "iphone_14"
		method(simulator, "StopSimulationAsync")(simulator)
		expect(active()):toBe "default"
		expect(runtime.device().id):toBe "desktop"
		expect(runtime.device().viewport):toEqual { 800, 600 }
		method(simulator, "SetDeviceAsync")(simulator, "xbox")
		method(simulator, "SetDeviceAsync")(simulator, "default")
		expect(active()):toBe "default"
		expect(runtime.device().viewport):toEqual { 800, 600 }
	end)

	it("restores a place that has no client device when its simulation stops", function(own)
		local place = boot(own)
		local engine, runtime = place.engine, place.runtime
		local environment = engine.environment
		local types = engine.datatypes
		local simulator = engine.service "StudioDeviceSimulatorService"
		local input, gui = engine.service "UserInputService", engine.service "GuiService"
		local camera = assert(engine.service("Workspace"):FindFirstChildOfClass "Camera")
		local function call(name: string, ...: unknown): unknown
			local answer = environment.method(simulator, name)(simulator, ...)
			return answer
		end
		environment.poke(input, "GamepadEnabled", true)
		expect((pcall(runtime.device))):toBe(false)
		call("SetDeviceAsync", "xbox")
		call("SetDeviceAsync", "iphone_14")
		call("SetOrientationAsync", types.Enum.ScreenOrientation.Portrait)
		expect(runtime.device().id):toBe "iphone_14"
		expect(camera.ViewportSize):toBe(types.Vector2.new(390, 763))
		call "StopSimulationAsync"
		expect(call "GetDeviceAsync"):toBe "default"
		expect((pcall(runtime.device))):toBe(false)
		expect((pcall(environment.method(gui, "IsTenFootInterface"), gui))):toBe(false)
		expect(camera.ViewportSize):toBe(types.Vector2.new(800, 600))
		expect(gui.TopbarInset):toBe(types.Rect.new(0, 0, 800, 0))
		expect(input.PreferredInput):toBe(types.Enum.PreferredInput.KeyboardAndMouse)
		expect({ input.TouchEnabled, input.GamepadEnabled }):toEqual { false, true }
	end)

	it("runs the Studio commands of every profile in the simulated place, twice in order", function(own)
		local place = boot(own)
		local scheduler = place.engine.environment.scheduler
		local function run(code: string): (boolean, unknown)
			local finished, ok, reply: unknown = false, false, nil
			scheduler.spawn(function()
				ok, reply = pcall(function(): unknown
					local value = Lute.chunk.load(code, { environment = place.runtime.globals })()
					return value
				end)
				finished = true
			end)
			for _ = 1, 400 do
				if finished then
					break
				end
				place.runtime.step(0.1)
			end
			return ok, reply
		end
		local first = Viewport.profile "console"
		local read, current = run(Viewport.scaling(first))
		expect(read):toBe(true)
		local mode = Viewport.scalingMode(tostring(current))
		expect(mode):toBe "ScaleToPhysicalSize"
		for _ = 1, 2 do
			for _, name in Profiles.NAMES do
				local view = Viewport.profile(name)
				local ok, reply = run(Viewport.source(view))
				expect(reply):toBe(Viewport.marker(view))
				expect(ok):toBe(true)
				expect(place.runtime.device().viewport):toEqual(SIZES[name])
			end
		end
		local _, chosen = run(Viewport.scaling(first))
		expect(Viewport.scalingMode(tostring(chosen))):toBe "ActualResolution"
		local reset, answer = run(Viewport.reset(first, mode))
		expect(answer):toBe "viewport-reset"
		expect(reset):toBe(true)
		local _, restored = run(Viewport.scaling(first))
		expect(Viewport.scalingMode(tostring(restored))):toBe(mode)
		run(Viewport.reset(first))
		expect((pcall(place.runtime.device))):toBe(false)

		local wrong = Viewport.profile "phone_portrait"
		wrong.width = 391
		local mismatched, reason = run(Viewport.source(wrong))
		expect(mismatched):toBe(false)
		expect(tostring(reason)):toContain "viewport_device_mismatch requested 391x763 observed 390x763"
	end)
end)

return nil
