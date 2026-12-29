--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local it, expect = Test.it, Test.expect
local json = require "@std/json"
local luau = require "@std/luau"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Environment = require "../src/roblox/environment"
local PlaceBoot = require "../src/roblox/place-boot"
local PlaceRuntime = require "../src/roblox/place-runtime"
local VM = require "../src/roblox/value"
local F = require "./lib/place-fixture"
local field, method, number = F.field, F.method, F.num
local memoryFiles, sourceFixture = F.memFiles, F.sourceFixture

local function mountProject(eng: PlaceRuntime.Engine, project: unknown)
	local fh = Lute.fixture.host
	local host: PlaceRuntime.Host<luau.Bytecode> = {
		readFile = function(): string
			return Lute.encode(project)
		end,
		compile = fh.compile,
		load = fh.load,
		encodeJson = fh.encodeJson,
		decodeJson = fh.decodeJson,
	}
	Roblox.buildPlaceTree(eng, "fixture.project.json", {
		host = host,
		cache = Roblox.createPlaceCache(host),
		files = Lute.fixture.files,
	})
end

it("place defaults preserve configured service behavior and release their own overrides", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local refuse = false
	binding.environment.fake("DataStoreService.GetDataStore", function()
		assert(not refuse, "configured store unavailable")
		return "configured store"
	end)
	local run = binding.service "RunService"
	local release = binding.environment.fakeOn(run, "IsStudio", constant(true))
	local fixture = sourceFixture({
		["services.luau"] = "return function() return {game:GetService('DataStoreService'):GetDataStore('isolated'), game:GetService('RunService'):IsStudio(), workspace:GetServerTimeNow()} end",
	}, { "DataModel", "DataStoreService", "RunService", "Workspace" }, { engine = binding })
	local read = method(fixture.run("Services", "services.luau"))
	local expected: { unknown } = { "configured store", true, 0 }
	expect(read()):toEqual(expected)
	refuse = true
	local ok, failure = pcall(read)
	assert(not ok)
	expect(tostring(failure)):toContain "configured store unavailable"
	refuse = false
	fixture.close()
	expect(binding.environment.method(run, "IsStudio")(run)):toBe(true)
	local store = binding.service "DataStoreService"
	expect(binding.environment.method(store, "GetDataStore")(store, "isolated")):toBe "configured store"
	expect((pcall(function()
		local ws = binding.service "Workspace"
		return binding.environment.method(ws, "GetServerTimeNow")(ws)
	end))):toBe(false)
	release()
end)

it("scripts read DateTime from the same virtual clock as os.time", function()
	local fixture = sourceFixture {
		["date.luau"] = [[
			return function()
				local now = DateTime.now()
				assert(typeof(now) == "DateTime" and now.UnixTimestamp == os.time())
				assert(DateTime.fromIsoDate(now:ToIsoDate()) == now)
				assert(DateTime.fromUnixTimestampMillis(now.UnixTimestampMillis) == now)
				assert(DateTime.fromUnixTimestamp(os.time()) <= now)
				return now.UnixTimestampMillis
			end
		]],
	}
	local read = method(fixture.run("Date", "date.luau"))
	local first = number(read())
	fixture.runtime.step(0.25)
	expect(number(read()) - first):toBe(250)
	fixture.close()
end)

it("place services follow virtual time and input while retaining content URIs", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local fixture = sourceFixture({
		["clock.luau"] = "return function() return workspace:GetServerTimeNow() end",
		["input.luau"] = "return function() return game:GetService('UserInputService'):GetLastInputType() end",
		["mesh.luau"] = "return game:GetService('AssetService'):CreateMeshPartAsync(Content.fromUri('rbxassetid://123')).MeshId",
		["empty.luau"] = "return game:GetService('AssetService'):CreateMeshPartAsync(Content.none)",
	}, { "DataModel", "RunService", "Workspace", "UserInputService", "AssetService" }, { engine = binding })
	local clock, input = method(fixture.run("Clock", "clock.luau")), method(fixture.run("Input", "input.luau"))
	local start = number(clock())
	fixture.runtime.step(0.25)
	assert(number(clock()) - start == 0.25 and input() == binding.datatypes.Enum.UserInputType.None)
	local service = binding.service "UserInputService"
	local event = binding.newInstance("InputObject", true)
	binding.environment.poke(event, "UserInputType", binding.datatypes.Enum.UserInputType.Touch)
	binding.environment.fire(service, "InputBegan", event, false)
	binding.environment.scheduler.drain(64)
	assert(
		input() == binding.datatypes.Enum.UserInputType.Touch
			and binding.environment.connectionsOfInstance(service) == 3
	)
	expect(fixture.run("Mesh", "mesh.luau")):toBe "rbxassetid://123"
	expect((pcall(fixture.run, "Empty", "empty.luau"))):toBe(false)
	fixture.close()
	expect(binding.environment.connectionsOfInstance(service)):toBe(0)
end)

it("project paths resolve beside the project and retain absolute source paths", function()
	for _, target in { "../modules/value.luau", "/modules/value.luau", "C:/modules/value.luau" } do
		local expected = if target == "../modules/value.luau" then "modules/value.luau" else target
		local fixture = sourceFixture {
			["config/fixture.json"] = json.serialize {
				tree = { ReplicatedStorage = { Value = { ["$path"] = target } } },
			},
			[expected] = "return 42",
		}
		local mounted = Roblox.buildPlaceTree(fixture.engine, "config/fixture.json", {
			cache = Roblox.createPlaceCache(fixture.host),
			host = fixture.host,
			files = memoryFiles(function(path: string): boolean
				return path == expected
			end),
		})
		local value = assert(fixture.engine.service("ReplicatedStorage"):FindFirstChild "Value")
		assert(value.ClassName == "ModuleScript" and mounted.sources[value] == expected)
	end
end)

it("bundled place clients run requested source with frame stepping and preserve signal require context", function()
	local bridge = Lute.fixture.bridge(nil, { handlerErrors = "raise" })
	local order: { string } = {}
	local fixture = sourceFixture({
		["fixture/shared.luau"] = "return {}",
		["fixture/client.luau"] = [[
local players = game:GetService("Players")
local player = players.LocalPlayer
assert(player.Name == "Fixture" and player.UserId == 7 and player.PlayerGui.Parent == player)
assert(workspace.CurrentCamera.ViewportSize == Vector2.new(640, 480))
local first = require("./shared")
local state = { same = nil }
local run = game:GetService("RunService")
run.RenderStepped:Connect(function() state.same = require("./shared") == first end)
run.RenderStepped:Wait()
return state
]],
	}, { "DataModel", "RunService", "Players", "HttpService" }, {
		engine = bridge.placeEngine(),
		client = { name = "Fixture", userId = 7, viewport = { x = 640, y = 480 } },
		beforeRender = function()
			table.insert(order, "layout")
		end,
	})
	fixture.module("shared", "fixture/shared.luau")
	local mod = fixture.module("Client", "fixture/client.luau")
	local result: VM.Value = nil
	fixture.engine.environment.event(fixture.engine.service "RunService", "RenderStepped"):Connect(function()
		table.insert(order, "render")
	end)
	bridge.environment.scheduler.spawnTagged({ context = "client", source = "fixture/client.luau" }, function()
		result = fixture.runtime.requireInstance(mod)
	end)
	expect(result):toBe(nil)
	fixture.runtime.step(1 / 60)
	expect(field(result, "same")):toBe(true)
	expect(order):toEqual { "layout", "render" }
	assert(#bridge.environment.errors == 0 and #fixture.engine.diagnostics == 0)
	fixture.close()
	bridge.close()
end)

it("place frame readers fail closed before publishing render events and reject invalid durations", function()
	local frames = 0
	local fixture = sourceFixture({}, nil, {
		beforeRender = function()
			error "layout reader failure"
		end,
	})
	fixture.engine.environment.event(fixture.engine.service "RunService", "RenderStepped"):Connect(function()
		frames += 1
	end)
	local ok, failure = pcall(fixture.runtime.step, 1 / 60)
	assert(not ok and frames == 0)
	expect(tostring(failure)):toContain "layout reader failure"
	for _, duration in { -1, math.huge, math.nan } do
		expect((pcall(fixture.runtime.step, duration))):toBe(false)
	end
end)

it("modeled preload reports fetched content and services start with Studio 0.744 defaults", function()
	local fixture = sourceFixture({}, { "DataModel", "ContentProvider" })
	local service = fixture.engine.service "ContentProvider"
	local preload = fixture.engine.environment.method(service, "PreloadAsync")
	local seen: { string }, statuses: { unknown } = {}, {}
	local function callback(asset: string, status: unknown)
		table.insert(seen, asset)
		table.insert(statuses, status)
	end
	preload(service, {}, callback)
	expect(#seen):toBe(0)
	local image = fixture.engine.newInstance "ImageLabel"
	fixture.engine.environment.poke(image, "Image", "rbxassetid://2")
	preload(service, { "rbxassetid://1", image, fixture.engine.newInstance "ImageLabel" }, callback)
	assert(table.find(seen, "rbxassetid://1") ~= nil and table.find(seen, "rbxassetid://2") ~= nil)
	for _, status in statuses do
		expect(tostring(status)):toBe "Enum.AssetFetchStatus.Success"
	end

	local binding = Lute.fixture.bridge().placeEngine()
	local gui, input = binding.service "GuiService", binding.service "UserInputService"
	local prop = binding.environment.propertyOf
	assert(
		prop(gui, "TouchControlsEnabled") == true
			and prop(gui, "GuiNavigationEnabled") == true
			and prop(gui, "MenuIsOpen") == false
	)
	assert(prop(input, "MouseIconEnabled") == true and prop(binding.service "ContentProvider", "RequestQueueSize") == 0)
end)

it("device simulator and desktop clients report captured Studio device facts", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local fixture = sourceFixture({
		["desktop.luau"] = 'local i, g = game:GetService("UserInputService"), game:GetService("GuiService"); local a = g:GetInsetArea(Enum.ScreenInsets.None); return { i.PreferredInput.Name, i.TouchEnabled, i.KeyboardEnabled, i.MouseEnabled, i.GamepadEnabled, g:IsTenFootInterface(), i:IsGamepadButtonDown(Enum.UserInputType.Gamepad1, Enum.KeyCode.ButtonA), #i:GetMouseButtonsPressed(), a.Width, a.Height }',
		["pads.luau"] = [[
return function(id)
	game:GetService("StudioDeviceSimulatorService"):SetDeviceAsync(id)
	local input, connected = game:GetService("UserInputService"), {}
	for _, pad in input:GetConnectedGamepads() do table.insert(connected, pad.Name) end
	return { #input:GetNavigationGamepads(), table.concat(connected, ","), input:GetGamepadConnected(Enum.UserInputType.Gamepad1), input:GamepadSupports(Enum.UserInputType.Gamepad1, Enum.KeyCode.ButtonA) }
end
]],
		["shape.luau"] = [[
return function()
	local sim, gui, out = game:GetService("StudioDeviceSimulatorService"), game:GetService("GuiService"), {}
	local function facts()
		local s, n, c = workspace.CurrentCamera.ViewportSize, gui:GetInsetArea(Enum.ScreenInsets.None), gui:GetInsetArea(Enum.ScreenInsets.CoreUISafeInsets)
		return string.format("%d,%d [%d,%d,%d,%d] [%d,%d,%d,%d] %s", s.X, s.Y, n.Min.X, n.Min.Y, n.Max.X, n.Max.Y, c.Min.X, c.Min.Y, c.Max.X, c.Max.Y, sim:GetOrientationAsync().Name)
	end
	sim:SetDeviceAsync("iphone_14"); sim:SetOrientationAsync(Enum.ScreenOrientation.Portrait); table.insert(out, facts())
	sim:SetDeviceAsync("iphone_14"); sim:SetOrientationAsync(Enum.ScreenOrientation.LandscapeLeft); sim:SetResolutionAsync(390, 844); table.insert(out, facts())
	sim:SetOrientationAsync(Enum.ScreenOrientation.Portrait); sim:SetResolutionAsync(800, 600); table.insert(out, facts())
	sim:SetDeviceAsync("hd_1080"); sim:SetResolutionAsync(800, 600); table.insert(out, facts())
	table.insert(out, (pcall(sim.SetOrientationAsync, sim, Enum.ScreenOrientation.Portrait)))
	sim:SetDeviceAsync("iphone_14"); table.insert(out, (pcall(sim.SetOrientationAsync, sim, "Landscape")))
	return out
end
]],
		["switch.luau"] = [[
return function(id)
	game:GetService("StudioDeviceSimulatorService"):SetDeviceAsync(id)
	local g, i = game:GetService("GuiService"), game:GetService("UserInputService")
	local v = workspace.CurrentCamera.ViewportSize
	return { g:IsTenFootInterface(), i.PreferredInput.Name, i.TouchEnabled, i.GamepadEnabled, g:GetGuiInset().Y, g:GetInsetArea(Enum.ScreenInsets.CoreUISafeInsets).Width, g:GetInsetArea(Enum.ScreenInsets.None).Min.X, v.X, v.Y }
end
]],
	}, { "DataModel", "GuiService", "UserInputService", "StudioDeviceSimulatorService" }, {
		engine = binding,
		client = { name = "Device", userId = 1, viewport = { x = 800, y = 600 } },
	})
	local expectedDesktop: { unknown } = { "KeyboardAndMouse", false, true, true, false, false, false, 0, 800, 600 }
	expect(fixture.run("Desktop", "desktop.luau")):toEqual(expectedDesktop)
	local pads = method(fixture.run("Pads", "pads.luau"))
	local xboxPads: { unknown }, phonePads: { unknown } = { 8, "Gamepad1", true, false }, { 8, "", false, false }
	expect(pads "xbox"):toEqual(xboxPads)
	expect(pads "iphone_14"):toEqual(phonePads)
	local switch = method(fixture.run("Switch", "switch.luau"))
	local xbox: { unknown } = { true, "Gamepad", false, true, 58, 1920, 0, 1920, 1080 }
	local phone: { unknown } = { false, "Touch", true, false, 58, 390, 0, 390, 763 }
	expect(switch "xbox"):toEqual(xbox)
	expect(switch "iphone_14"):toEqual(phone)
	expect((pcall(switch, "unknown_device"))):toBe(false)
	local captured: { unknown } = {
		"390,763 [0,-105,390,739] [0,0,390,705] Portrait",
		"296,844 [-47,-58,343,786] [0,0,296,786] LandscapeLeft",
		"600,719 [0,-105,600,695] [0,0,600,661] Portrait",
		"800,600 [0,-58,800,542] [0,0,800,542] LandscapeLeft",
		false,
		false,
	}
	expect(method(fixture.run("Shape", "shape.luau"))()):toEqual(captured)
	fixture.close()
end)

it("mounts implicit datatype values, attributes and legacy Content properties", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local eng = bridge.placeEngine()
	mountProject(eng, {
		tree = {
			["$attributes"] = { rootMarker = "root" },
			Lighting = {
				["$properties"] = { Ambient = { 0.2, 0.3, 0.4 }, OutdoorAmbient = { Color3 = { 0.4, 0.5, 0.6 } } },
			},
			Workspace = {
				["$attributes"] = { serviceMarker = true },
				Part = {
					["$className"] = "Part",
					["$attributes"] = { childMarker = 42 },
					["$properties"] = {
						Anchored = { Bool = true },
						CanCollide = { Bool = false },
						Transparency = { Float32 = 0.25 },
						Size = { 4, 2, 6 },
						CFrame = { 1, 2, 3, 1, 0, 0, 0, 1, 0, 0, 0, 1 },
					},
				},
				Image = {
					["$className"] = "ImageLabel",
					["$properties"] = { AnchorPoint = { 0.5, 0.25 }, ImageRectSize = { Vector2 = { 10, 20 } } },
				},
			},
			ReplicatedStorage = {
				Folder = {
					["$className"] = "Folder",
					SurfaceAppearance = {
						["$className"] = "SurfaceAppearance",
						["$properties"] = {
							ColorMap = "rbxasset://textures/color.png",
							NormalMap = "rbxasset://textures/normal.png",
							MetalnessMap = "rbxasset://textures/metalness.png",
							RoughnessMap = "rbxasset://textures/roughness.png",
							AlphaMode = "Transparency",
						},
					},
				},
			},
		},
	})
	local lib = eng.datatypes
	assert(
		eng.game:GetAttribute "rootMarker" == "root" and eng.service("Workspace"):GetAttribute "serviceMarker" == true
	)
	assert(
		eng.service("Lighting").Ambient == lib.Color3.new(0.2, 0.3, 0.4)
			and eng.service("Lighting").OutdoorAmbient == lib.Color3.new(0.4, 0.5, 0.6)
	)
	local part = assert(eng.service("Workspace"):FindFirstChild "Part")
	assert(
		part:GetAttribute "childMarker" == 42
			and part.Size == lib.Vector3.new(4, 2, 6)
			and part.CFrame == lib.CFrame.new(1, 2, 3)
	)
	assert(part.Anchored == true and part.CanCollide == false and part.Transparency == 0.25)
	local image = assert(eng.service("Workspace"):FindFirstChild "Image")
	assert(image.AnchorPoint == lib.Vector2.new(0.5, 0.25) and image.ImageRectSize == lib.Vector2.new(10, 20))

	local folder = assert(eng.service("ReplicatedStorage"):FindFirstChild "Folder")
	local surface = assert(assert(folder:FindFirstChild "SurfaceAppearance"):Clone())
	local mesh = eng.newInstance "MeshPart"
	surface.Parent = mesh
	local appearance = assert(mesh:FindFirstChildWhichIsA "SurfaceAppearance")
	for _, pair in
		{
			{ "ColorMapContent", "color" },
			{ "NormalMapContent", "normal" },
			{ "MetalnessMapContent", "metalness" },
			{ "RoughnessMapContent", "roughness" },
		}
	do
		expect(Environment.read(Environment.read(appearance, pair[1]), "Uri")):toBe(`rbxasset://textures/{pair[2]}.png`)
	end
	expect(appearance.AlphaMode):toBe(lib.Enum.AlphaMode.Transparency)
end)

it("boots mounted scripts and validates frame cadence and final viewport dimensions", function(own)
	local files = {
		["fixture.json"] = json.serialize {
			tree = {
				Lighting = {
					["$properties"] = { Ambient = { Color3 = { 0.2, 0.3, 0.4 } }, LightingStyle = "Realistic" },
				},
				Workspace = {
					Stand = {
						["$className"] = "Part",
						["$properties"] = {
							Size = { Vector3 = { 4, 2, 6 } },
							Shape = { Enum = 1 },
							CFrame = {
								CFrame = {
									position = { 1, 2, 3 },
									orientation = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } },
								},
							},
						},
					},
				},
				ServerScriptService = {
					Main = { ["$path"] = "main.server.luau" },
					Value = { ["$path"] = "value.luau" },
				},
			},
		},
		["main.server.luau"] = 'shared.answer = require("./Value")',
		["value.luau"] = "return 42",
		["empty.json"] = json.serialize { tree = {} },
	}
	local fixture = sourceFixture(files)
	local created = 0
	local deps: PlaceBoot.Deps<luau.Bytecode> = {
		newEngine = function()
			created += 1
			local bridge = Lute.fixture.bridge()
			own(bridge.close)
			return bridge.placeEngine()
		end,
		host = fixture.host,
		cache = Roblox.createPlaceCache(fixture.host),
		files = memoryFiles(function(path: string): boolean
			return files[path] ~= nil
		end),
	}
	local baseConfig: PlaceBoot.Config = {
		projectPath = "fixture.json",
		identity = { universeId = 1, placeId = 2, placeVersion = 3 },
		subject = { name = "Fixture", userId = 4, jobId = "fixture" },
		aliases = {},
		firstViewport = { x = 1, y = 1 },
		finalViewport = { x = 640, y = 480 },
		frames = 1,
		engineProvidedInput = false,
	}
	local report = Roblox.bootPlace(baseConfig, deps)
	local types = report.engine.datatypes
	local stand = assert(report.engine.service("Workspace"):FindFirstChild "Stand")
	assert(
		#report.diagnostics == 0
			and Environment.read(report.runtime.globals.shared, "answer") == 42
			and report.engine.game.PlaceId == 2
	)
	assert(
		report.engine.service("Lighting").Ambient == types.Color3.new(0.2, 0.3, 0.4)
			and report.engine.service("Lighting").LightingStyle == types.Enum.LightingStyle.Realistic
	)
	assert(
		report.engine.game.RunService == report.engine.service "RunService" and stand.Size == types.Vector3.new(4, 2, 6)
	)
	assert(
		stand.Shape == types.Enum.PartType.Block
			and stand.CFrame == types.CFrame.new(1, 2, 3)
			and report.player.Character ~= nil
	)
	assert(
		not pcall(report.runtime.requireInstance, report.player)
			and not pcall(report.runtime.requireInstance, "@missing/module")
	)

	local invalidColor: { unknown } = { 0.2, "invalid", 0.4 }
	files["fixture.json"] =
		json.serialize { tree = { Lighting = { ["$properties"] = { Ambient = { Color3 = invalidColor } } } } }
	expect((pcall(Roblox.buildPlaceTree, report.engine, "fixture.json", {
		host = fixture.host,
		cache = Roblox.createPlaceCache(fixture.host),
		files = memoryFiles(constant(false)),
	}))):toBe(false)

	baseConfig.projectPath = "empty.json"
	for _, seconds in { 1 / 30, 1 / 15 } do
		baseConfig.frameSeconds = seconds
		local stages: { string } = {}
		baseConfig.observe = function(stage: PlaceBoot.Stage, view: PlaceBoot.View)
			if stage == "client" or stage == "viewport" then
				local camera = Environment.assertInstance(view.engine.service("Workspace").CurrentCamera)
				table.insert(stages, stage .. ":" .. tostring(camera.ViewportSize))
			end
		end
		local timed = Roblox.bootPlace(baseConfig, deps)
		expect(stages):toEqual { "client:1, 1", "viewport:640, 480" }
		expect(timed.engine.environment.scheduler.clock()):toBeCloseTo(10 * seconds)
		local durations: { number } = {}
		timed.engine.environment
			.event(timed.engine.service "RunService", "RenderStepped")
			:Connect(function(delta: unknown)
				table.insert(durations, number(delta))
			end)
		timed.step()
		expect(durations):toEqual { seconds }
	end
	local before = created
	for _, bad in { 0, -1, math.huge, math.nan } do
		baseConfig.frameSeconds = bad
		throws("frame duration must be positive and finite", Roblox.bootPlace, baseConfig, deps)
	end
	baseConfig.frameSeconds = 1 / 30
	for _, dim in { 0, -1, math.huge, math.nan } do
		baseConfig.finalViewport = { x = dim, y = 480 }
		throws("final viewport width must be positive and finite", Roblox.bootPlace, baseConfig, deps)
		baseConfig.finalViewport = { x = 640, y = dim }
		throws("final viewport height must be positive and finite", Roblox.bootPlace, baseConfig, deps)
	end
	expect(created):toBe(before)
end)

return nil
