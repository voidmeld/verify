--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local boot = require "./booted-place"

local Profiles = Roblox.deviceProfiles
local Viewport = Lute.scenario.viewport

local SIZES: { [string]: { number } } = {
	console = { 1919, 1080 },
	desktop = { 1919, 1080 },
	phone_landscape = { 749, 389 },
	phone_portrait = { 389, 762 },
}

describe("named device profiles", function()
	it("names captured simulator devices and refuses unknown names with the list", function()
		expect(Profiles.NAMES):toEqual { "console", "desktop", "phone_landscape", "phone_portrait" }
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
		expect(tostring(reason)):toContain "console, desktop, phone_landscape, phone_portrait"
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
		expect(gui.TopbarInset):toBe(types.Rect.new(164, 0, 749, 58))
		expect(options.topLeft):toBe(types.Vector2.new(0, 58))
		bridge.close()
	end)

	it("requests each captured resolution explicitly and keeps the device size only where none is captured", function()
		expect(Viewport.profile "desktop"):toEqual {
			name = "desktop",
			device = "hd_1080",
			width = 1919,
			height = 1080,
			requestWidth = 1920,
			requestHeight = 1080,
		}
		local landscape = Viewport.profile "phone_landscape"
		expect({ landscape.requestWidth, landscape.requestHeight, landscape.orientation }):toEqual {
			844,
			390,
			"LandscapeLeft",
		}
		expect(Viewport.source(landscape)):toContain "SetResolutionAsync(844, 390)"
		expect(Viewport.source(Viewport.profile "console")):toContain "SetResolutionAsync(1920, 1080)"

		local view = Viewport.profile "phone_portrait"
		expect(view):toEqual {
			name = "phone_portrait",
			device = "iphone_14",
			width = 389,
			height = 762,
			orientation = "Portrait",
			deviceResolution = true,
		}
		local source = Viewport.source(view)
		expect(source):toContain 'SetOrientationAsync(Enum.ScreenOrientation["Portrait"])'
		expect(string.find(source, "SetResolutionAsync", 1, true)):toBe(nil)
		expect(Viewport.source { name = "wide", device = "hd_1080", width = 1919, height = 1080 }):toContain "SetResolutionAsync(1919, 1080)"
		view.requestWidth = 390
		expect((pcall(Viewport.source, view))):toBe(false)
	end)

	it("answers the simulated device id only while a device is set", function(own)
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
		local ok, reason: unknown = pcall(method(simulator, "GetDeviceAsync"), simulator)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "unsupported_method: StudioDeviceSimulatorService.GetDeviceAsync"
		method(simulator, "SetDeviceAsync")(simulator, "xbox")
		expect(method(simulator, "GetDeviceAsync")(simulator)):toBe "xbox"
		method(simulator, "SetDeviceAsync")(simulator, "iphone_14")
		expect(method(simulator, "GetDeviceAsync")(simulator)):toBe "iphone_14"
		method(simulator, "StopSimulationAsync")(simulator)
		expect((pcall(method(simulator, "GetDeviceAsync"), simulator))):toBe(false)
		expect(runtime.device().id):toBe "desktop"
	end)

	it("reads back every profile when the Studio viewport commands run in the simulated place", function(own)
		local place = boot(own)
		local scheduler = place.engine.environment.scheduler
		for _, name in Profiles.NAMES do
			local view = Viewport.profile(name)
			local reply: unknown = nil
			scheduler.spawn(function()
				reply = Lute.chunk.load(Viewport.source(view), { environment = place.runtime.globals })()
			end)
			for _ = 1, 20 do
				place.runtime.step(0.1)
			end
			expect(reply):toBe(Viewport.marker(view))
			expect(place.runtime.device().viewport):toEqual(SIZES[name])
		end
	end)
end)

return nil
