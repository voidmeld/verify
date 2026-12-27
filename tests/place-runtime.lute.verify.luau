--!strict
--!nolint LocalUnused

local Test = require "./harness"
local it, expect = Test.it, Test.expect

local json = require "@std/json"
local luau = require "@std/luau"

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Environment = require "../src/roblox/environment"
local PlaceBoot = require "../src/roblox/place-boot"
local PlaceRuntime = require "../src/roblox/place-runtime"
local VM = require "../src/roblox/value"
type Instance = PlaceRuntime.Instance

local field = Environment.vm.read

local function method(value: VM.Value): (...unknown) -> ...VM.Value
	return function(...: unknown): ...VM.Value
		return Environment.invoke(value, ...)
	end
end

local function record(value: unknown)
	assert(type(value) == "table")
	return value
end

local function number(value: unknown): number
	assert(type(value) == "number")
	return value
end

local function memoryFiles(exists: (string) -> boolean)
	return {
		exists = exists,
		fileType = function(): string
			return "file"
		end,
		listDirectory = function(): { { name: string, type: string } }
			return {}
		end,
	}
end

local function engine(): Roblox.PlaceBootEngine
	local environment = Roblox.testEnvironment { undeclaredWrites = true, undeclaredReads = "nil" }
	local declared: { [string]: boolean } = { Animator = true, Animation = true, AnimationTrack = true }
	local events: { [string]: { string } } = {
		RunService = {
			"RenderStepped",
			"PreRender",
			"PreAnimation",
			"Stepped",
			"PreSimulation",
			"PostSimulation",
			"Heartbeat",
		},
		Players = { "PlayerAdded" },
		Player = { "CharacterAdded" },
	}
	local function make(kind: string): Instance
		if not declared[kind] then
			if Environment.BASIC_CLASSES[kind] == nil then
				environment.defineClass(kind, { super = "Instance", events = events[kind] })
			end
			declared[kind] = true
		end
		return assert(environment.createInstance(kind))
	end
	local game = make "DataModel"
	local services: { [string]: Instance }, diagnostics: { PlaceRuntime.Diagnostic } = {}, {}
	local source = function(): string
		return "fixture"
	end
	return {
		environment = environment,
		game = game,
		newInstance = make,
		isInstance = Roblox.isInstance,
		service = function(name: string): Instance
			if services[name] == nil then
				services[name] = make(name)
				services[name].Parent = game
			end
			return services[name]
		end,
		datatypes = Roblox.datatypes,
		diagnostics = diagnostics,
		record = function(kind: string, text: string, origin: string)
			table.insert(diagnostics, { kind = kind, text = text, source = origin })
		end,
		setSourceResolver = function(nextSource: () -> string)
			source = nextSource
		end,
		currentSource = function(): string
			return source()
		end,
		typeName = Roblox.typeName,
		surface = {
			services = {},
			memberKind = function(): string?
				return nil
			end,
			memberType = function(): string?
				return nil
			end,
		},
	}
end

type FixtureOpts = { engine: PlaceRuntime.Engine?, client: PlaceRuntime.Client?, beforeRender: (() -> ())? }

local function sourceFixture(sources: { [string]: string }, methodDoubles: { string }?, options: FixtureOpts?)
	local settings: FixtureOpts = options or {}
	local binding = settings.engine or engine()
	local compilations = 0
	local host: PlaceRuntime.Host<luau.Bytecode> = {
		readFile = function(path: string): string
			return assert(sources[path], path)
		end,
		compile = function(source: string): luau.Bytecode
			compilations += 1
			return luau.compile(source)
		end,
		load = function(code: luau.Bytecode, name: string, globals: { [string]: unknown }): () -> VM.Value
			return luau.load(code, name, globals)
		end,
		encodeJson = function(value: unknown): string
			return Lute.encode(value)
		end,
		decodeJson = json.deserialize,
	}
	local mounted: PlaceRuntime.Mounted = { root = binding.game, scripts = {}, sources = {} }
	local runtime = Roblox.createPlaceRuntime(binding, mounted, {
		aliases = { fixture = "fixture" },
		cache = Roblox.createPlaceCache(host),
		host = host,
		methodDoubles = methodDoubles or { "DataModel", "RunService", "HttpService" },
		client = settings.client,
		beforeRender = settings.beforeRender,
	})
	local function mod(name: string, path: string, parent: Instance?): Instance
		local object = binding.newInstance "ModuleScript"
		object.Name = name
		object.Parent = parent or binding.game
		mounted.sources[object] = path
		return object
	end
	return {
		compilations = function(): number
			return compilations
		end,
		engine = binding,
		host = host,
		mounted = mounted,
		runtime = runtime,
		module = mod,
		run = function(name: string, path: string): VM.Value
			return runtime.requireInstance(mod(name, path))
		end,
		close = function()
			for _, close in runtime.closeHandlers do
				close()
			end
		end,
	}
end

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

it("loads fixture source with the mounted anchor's existing module cache", function()
	local bridge = Lute.fixture.bridge(nil, { handlerErrors = "raise" })
	local fixture = sourceFixture(
		{ ["state.luau"] = "return {}", ["fixture.luau"] = 'assert(script.Name == "State"); return require("./State")' },
		nil,
		{ engine = bridge.placeEngine(), client = { name = "Fixture", userId = 7, viewport = { x = 640, y = 480 } } }
	)
	local anchor = fixture.module("State", "state.luau")
	local state = fixture.runtime.requireInstance(anchor)
	expect(fixture.runtime.loadFixture("fixture.luau", anchor)):toBe(state)
	expect(fixture.runtime.loadFixture("fixture.luau", anchor)):toBe(state)
	local otherRoot = fixture.engine.newInstance "Folder"
	otherRoot.Parent = fixture.engine.game
	local otherAnchor = fixture.module("State", "state.luau", otherRoot)
	local otherState = fixture.runtime.requireInstance(otherAnchor)
	assert(otherState ~= state and fixture.runtime.loadFixture("fixture.luau", otherAnchor) == otherState)
	local clientStates: { VM.Value } = {}
	bridge.environment.scheduler.spawnTagged({ context = "client", source = "fixture.luau" }, function()
		for _, mountedAnchor in { anchor, otherAnchor } do
			local clientState = fixture.runtime.requireInstance(mountedAnchor)
			assert(clientState ~= state and clientState ~= otherState)
			expect(fixture.runtime.loadFixture("fixture.luau", mountedAnchor)):toBe(clientState)
			table.insert(clientStates, clientState)
		end
	end)
	fixture.runtime.step(1 / 60)
	assert(
		#clientStates == 2
			and clientStates[1] ~= clientStates[2]
			and #bridge.environment.errors == 0
			and fixture.compilations() == 2
	)
	local ok, failure = pcall(fixture.runtime.loadFixture, "fixture.luau", fixture.engine.newInstance "ModuleScript")
	assert(not ok)
	expect(tostring(failure)):toContain "fixture anchor is not mounted in this runtime"
	fixture.close()
end)

it("place tweens share progressive interpolation and easing with the engine", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local fixture = sourceFixture({
		["tween.luau"] = [[
local service = game:GetService("TweenService")
local frame = Instance.new("Frame")
local tween = service:Create(frame, TweenInfo.new(1, Enum.EasingStyle.Linear), {Position = UDim2.fromOffset(100, 200)})
tween:Play()
return {
	position = function() return frame.Position.X.Offset end,
	ease = service:GetValue(0.5, Enum.EasingStyle.Cubic, Enum.EasingDirection.Out),
	cancel = function() tween:Cancel() end,
	dispose = function() tween:Destroy() frame:Destroy() end,
}
]],
	}, { "DataModel", "RunService", "TweenService" }, { engine = binding })
	local loaded, result = pcall(fixture.run, "Tween", "tween.luau")
	assert(loaded, Lute.encode(binding.diagnostics))
	local pos, cancel, dispose =
		method(field(result, "position")), method(field(result, "cancel")), method(field(result, "dispose"))
	assert(pos() == 0 and field(result, "ease") == 0.875)
	fixture.runtime.step(0.5)
	expect(pos()):toBe(50)
	cancel()
	fixture.runtime.step(0.5)
	expect(pos()):toBe(50)
	dispose()
	expect(binding.environment.scheduler.failures):toEqual {}
end)

it("MemoryStore handles require a published place and preserve names without backend simulation", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local fixture = sourceFixture({
		["unpublished.luau"] = 'local ok, err = pcall(function() return game:GetService("MemoryStoreService"):GetHashMap("first") end); assert(not ok); return tostring(err)',
		["handles.luau"] = [[
local s = game:GetService("MemoryStoreService")
local first = s:GetHashMap("first")
assert(first:IsA("MemoryStoreHashMap") and first.Name == "Instance" and first.Parent == s)
assert(s:GetHashMap("first") == first and s:GetHashMap("second") ~= first and s:GetHashMap(""):IsA("MemoryStoreHashMap"))
assert(s:GetHashMap(1) == s:GetHashMap("1"))
local ok, err = pcall(function() return first:GetAsync("key") end)
assert(not ok and string.find(tostring(err), "unsupported_method: MemoryStoreHashMap.GetAsync", 1, true))
return true
]],
	}, { "DataModel", "MemoryStoreService" }, { engine = binding })
	expect(fixture.run("Unpublished", "unpublished.luau")):toContain "You must publish this place"
	binding.environment.poke(binding.game, "GameId", 1)
	expect(fixture.run("Handles", "handles.luau")):toBe(true)
end)

it("humanoid transitions require a parented model and state flags notify without cloning", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local fixture = sourceFixture({
		["state.luau"] = [[
local rig, root, humanoid = Instance.new("Model"), Instance.new("Part"), Instance.new("Humanoid")
root.Name = "HumanoidRootPart"; root.Parent = rig; humanoid.Parent = rig
local changes = {}
humanoid.StateChanged:Connect(function(old, new) table.insert(changes, {old.Name, new.Name}) end)
return {
	state = function() return humanoid:GetState().Name end,
	parent = function() rig.Parent = workspace end,
	change = function() humanoid:ChangeState(Enum.HumanoidStateType.Physics) end,
	detach = function() rig.Parent = nil end,
	changes = changes,
}
]],
		["flags.luau"] = [[
local h, st, events = Instance.new("Humanoid"), Enum.HumanoidStateType.Ragdoll, {}
h.StateEnabledChanged:Connect(function(s, e) table.insert(events, {s.Name, e}) end)
local initial = h:GetStateEnabled(st)
h:SetStateEnabled(st, false); h:SetStateEnabled(st, false); h:SetStateEnabled(Enum.HumanoidStateType.None, false)
return {initial=initial, disabled=h:GetStateEnabled(st), copy=h:Clone():GetStateEnabled(st), none=h:GetStateEnabled(Enum.HumanoidStateType.None), events=events}
]],
	}, { "DataModel", "Humanoid", "RunService" }, { engine = binding })
	local subject = fixture.run("State", "state.luau")
	local state, change = method(field(subject, "state")), method(field(subject, "change"))
	expect(state()):toBe "None"
	change()
	fixture.runtime.step(0.1)
	expect(state()):toBe "None"
	method(field(subject, "parent"))()
	expect(state()):toBe "Running"
	change()
	expect(state()):toBe "Running"
	fixture.runtime.step(0.1)
	expect(state()):toBe "Physics"
	expect(field(subject, "changes")):toEqual { { "Running", "Physics" } }
	method(field(subject, "detach"))()
	expect(state()):toBe "None"
	expect(binding.environment.scheduler.failures):toEqual {}

	local events: { { unknown } } = { { "Ragdoll", false }, { "Ragdoll", false } }
	expect(fixture.run("Flags", "flags.luau")):toEqual {
		initial = true,
		disabled = false,
		copy = true,
		none = true,
		events = events,
	}
end)

it("loading-screen removal and instrumented debug functions run cleanly", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local fixture = sourceFixture({
		["arrival.luau"] = 'local ready = false; task.spawn(function() game:GetService("ReplicatedFirst"):RemoveDefaultLoadingScreen(); ready = true end); return function() return ready end',
	}, { "DataModel", "ReplicatedFirst" }, { engine = binding })
	local ready = method(fixture.run("Arrival", "arrival.luau"))
	binding.environment.scheduler.drain(64)
	expect(binding.environment.scheduler.failures):toEqual {}
	expect(ready()):toBe(true)

	local before = table.clone(debug)
	local dbgFixture = sourceFixture {
		["instrumented.luau"] = 'debug.setmemorycategory("fixture"); debug.profilebegin("work"); local r = 6 * 7; debug.profileend(); return {r, type(debug.traceback), (pcall(debug.profilebegin, {}))}',
	}
	local expected: { unknown } = { 42, "function", false }
	expect(dbgFixture.run("Instrumented", "instrumented.luau")):toEqual(expected)
	expect(debug):toEqual(before)
end)

it("place defaults preserve configured service behavior and release their own overrides", function()
	local binding = Lute.fixture.bridge().placeEngine()
	local refuse = false
	binding.environment.fake("DataStoreService.GetDataStore", function()
		assert(not refuse, "configured store unavailable")
		return "configured store"
	end)
	local run = binding.service "RunService"
	local release = binding.environment.fakeOn(run, "IsStudio", function()
		return true
	end)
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

it("CollectionService shares Instance tags and matches native DataModel entry and pending removal", function()
	local fixture = sourceFixture({}, { "DataModel", "RunService", "HttpService", "CollectionService" })
	local env, game = fixture.engine.environment, fixture.engine.game
	local service = fixture.engine.service "CollectionService"
	local get = env.method(service, "GetTagged")
	local events: { string } = {}
	local function subscribe(sig: Environment.Signal, name: string)
		sig:Connect(function(value: unknown)
			local obj = Environment.assertInstance(value)
			table.insert(events, `{name}:{obj:HasTag "Hot"}:{obj:IsDescendantOf(game)}:{#record(get(service, "Hot"))}`)
		end)
	end
	local added = env.method(service, "GetInstanceAddedSignal")(service, "Hot")
	local removed = env.method(service, "GetInstanceRemovedSignal")(service, "Hot")
	local addedSignal = assert(fixture.runtime.tagAdded.Hot)
	local removedSignal = assert(fixture.runtime.tagRemoved.Hot)
	assert(added == addedSignal and removed == removedSignal)
	subscribe(addedSignal, "added")
	subscribe(removedSignal, "removed")
	local object = fixture.engine.newInstance "Folder"
	object:AddTag "Hot"
	expect(get(service, "Hot")):toEqual {}
	object.Parent = game
	object:AddTag "Hot"
	env.method(service, "RemoveTag")(service, object, "Hot")
	env.method(service, "AddTag")(service, object, "Hot")
	env.method(service, "AddTag")(service, object, "Hot")
	object.Parent = nil
	object.Parent = game
	object:RemoveTag "Hot"
	object:AddTag "Hot"
	object:Destroy()
	expect(events):toEqual {
		"added:true:true:1",
		"removed:false:true:0",
		"added:true:true:1",
		"removed:true:true:0",
		"added:true:true:1",
		"removed:false:true:0",
		"added:true:true:1",
		"removed:true:true:0",
	}
	assert(object:HasTag "Hot")
	expect(get(service, "Hot")):toEqual {}
	table.clear(events)
	local parent, child, container =
		fixture.engine.newInstance "Folder", fixture.engine.newInstance "Folder", fixture.engine.newInstance "Folder"
	parent:AddTag "Hot"
	child:AddTag "Hot"
	child.Parent = parent
	parent.Parent = game
	expect(events):toEqual { "added:true:true:1", "added:true:true:2" }
	table.clear(events)
	container.Parent = game
	parent.Parent = container
	expect(events):toEqual {}
	parent.Parent = nil
	expect(events):toEqual { "removed:true:true:1", "removed:true:true:0" }
	game:AddTag "Hot"
	expect(get(service, "Hot")):toEqual { game }
	game:RemoveTag "Hot"
	fixture.close()
	expect(env.liveConnections()):toBe(0)
end)

it("ModuleScript preserves native type/typeof, caches by identity and resolves relative/init paths", function()
	local fixture = sourceFixture {
		["fixture/Kinds.luau"] = "return {type(script),typeof(script),type(shared.object),typeof(shared.object),type(shared.signal),typeof(shared.signal),type(shared.connection),typeof(shared.connection),type({__state={class={instance=true}}}),typeof({__state={class={instance=true}}})}",
		["value.luau"] = "shared.executions = (shared.executions or 0) + 1; return { execution = shared.executions }",
		["package/init.luau"] = 'return { relative = require("./Shared"), own = require("@self/Value") }',
		["package/value.luau"] = "return 42",
		["package/main.luau"] = 'return { sibling = require("./Value"), parent = require("../Shared") }',
		["shared.luau"] = "return 7",
		["obj.luau"] = "return {}",
		["deep.luau"] = 'return { require("../../Shared"), require("./../../Shared"), require(".././../Shared") }',
		["escape.luau"] = 'return require("../../../../Missing")',
	}
	local env = fixture.engine.environment
	env.defineClass("VirtualInput", { super = "Object", creatable = false })
	local object, sig = env.createEngineObject "VirtualInput", env.newSignal()
	local conn = sig:Connect(function() end)
	fixture.runtime.globals.shared = { object = object, signal = sig, connection = conn }
	expect(fixture.run("Kinds", "fixture/Kinds.luau")):toEqual {
		"userdata",
		"Instance",
		"userdata",
		"Object",
		"userdata",
		"RBXScriptSignal",
		"userdata",
		"RBXScriptConnection",
		"table",
		"table",
	}
	conn:Disconnect()
	env.releaseObject(object)

	local first, second = fixture.module("First", "value.luau"), fixture.module("Second", "value.luau")
	local firstVal = fixture.runtime.requireInstance(first)
	assert(fixture.runtime.requireInstance(first) == firstVal and firstVal ~= fixture.runtime.requireInstance(second))
	assert(Environment.read(fixture.runtime.globals.shared, "executions") == 2 and fixture.compilations() == 2)

	local pkg = fixture.module("Package", "package/init.luau")
	fixture.module("Value", "package/value.luau", pkg)
	local main = fixture.module("Main", "package/main.luau", pkg)
	local shared = fixture.module("Shared", "shared.luau")
	local pkgVal, mainVal = fixture.runtime.requireInstance(pkg), fixture.runtime.requireInstance(main)
	assert(
		field(pkgVal, "relative") == 7
			and field(pkgVal, "own") == 42
			and field(mainVal, "sibling") == 42
			and field(mainVal, "parent") == 7
	)

	local outer = fixture.module("Outer", "obj.luau")
	local inner = fixture.module("Inner", "obj.luau", outer)
	local deep = fixture.module("Deep", "deep.luau", inner)
	local expected = fixture.runtime.requireInstance(shared)
	local values = record(fixture.runtime.requireInstance(deep))
	expect(#values):toBe(3)
	for _, value in values do
		expect(value == expected):toBe(true)
	end
	expect((pcall(fixture.runtime.requireInstance, fixture.module("Escape", "escape.luau", inner)))):toBe(false)
	expect(fixture.engine.diagnostics[1].text):toContain "place runtime cannot resolve require"
end)

it("HttpService encodes nil as JSON null and preserves native null and table encoding rules", function(own)
	local fixture = sourceFixture {
		["json.luau"] = 'local h = game:GetService("HttpService"); return { h:JSONEncode(nil), h:JSONEncode(false), h:JSONEncode("hello"), h:JSONEncode({1, 2}) }',
	}
	expect(fixture.run("Json", "json.luau")):toEqual { "null", "false", '"hello"', "[1,2]" }

	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local native = sourceFixture(
		{ ["json-values.luau"] = require "./fixtures/http-json-values" },
		nil,
		{ engine = bridge.placeEngine() }
	)
	local ok, result = pcall(native.run, "JsonValues", "json-values.luau")
	expect(native.engine.diagnostics):toEqual {}
	expect(ok and result):toBe(true)
end)

it("ModuleScript repeats runtime and compile errors and runtime installs only selected method doubles", function()
	local fixture = sourceFixture { ["failure.luau"] = 'error("module fixture failure")', ["syntax.luau"] = "return (" }
	for _, name in { "failure", "syntax" } do
		local object, errors: { string } = fixture.module(name, name .. ".luau"), {}
		for _ = 1, 2 do
			local ok, failure = pcall(fixture.runtime.requireInstance, object)
			assert(not ok)
			table.insert(errors, tostring(failure))
		end
		assert(errors[1] == errors[2])
		expect(errors[1]):toContain "Requested module experienced an error while loading"
		expect(errors[1]):toContain(if name == "failure" then "module fixture failure" else "syntax")
	end
	assert(
		#fixture.engine.diagnostics == 2
			and fixture.engine.diagnostics[1].source == "failure.luau"
			and fixture.engine.diagnostics[2].source == "syntax.luau"
	)
	expect(fixture.engine.diagnostics[1].text):toContain "module fixture failure"
	local missing = fixture.module("Missing", "absent.luau")
	fixture.mounted.sources[missing] = nil
	assert(
		not pcall(fixture.runtime.requireInstance, missing)
			and not pcall(fixture.runtime.requireInstance, fixture.engine.game)
	)

	assert(fixture.engine.game.GetService == fixture.engine.game.GetService)
	local get = fixture.engine.environment.method(fixture.engine.game, "GetService")
	assert(get(fixture.engine.game, "RunService") == fixture.engine.service "RunService")
	expect(fixture.engine.service("ContentProvider").PreloadAsync):toBe(nil)
	fixture.close()
	expect(fixture.engine.service("HttpService").JSONEncode):toBe(nil)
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
		files = memoryFiles(function()
			return false
		end),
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
		expect(function()
			Roblox.bootPlace(baseConfig, deps)
		end):toThrow "frame duration must be positive and finite"
	end
	baseConfig.frameSeconds = 1 / 30
	for _, dim in { 0, -1, math.huge, math.nan } do
		baseConfig.finalViewport = { x = dim, y = 480 }
		expect(function()
			Roblox.bootPlace(baseConfig, deps)
		end):toThrow "final viewport width must be positive and finite"
		baseConfig.finalViewport = { x = 640, y = dim }
		expect(function()
			Roblox.bootPlace(baseConfig, deps)
		end):toThrow "final viewport height must be positive and finite"
	end
	expect(created):toBe(before)
end)

it("remote events preserve packet order and nils, and particles validate counts and record metadata", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local binding = bridge.placeEngine()
	local fixture = sourceFixture(
		{},
		{ "DataModel", "RunService", "HttpService", "RemoteEvent", "UnreliableRemoteEvent", "ParticleEmitter" },
		{ engine = binding, client = { name = "Sender", userId = 7, viewport = { x = 800, y = 600 } } }
	)
	local result: unknown = nil
	binding.environment.scheduler.spawnTagged({ context = "client", source = "remote-order" }, function()
		result = Lute.chunk.load(
			[[
local log = {}
for _, class in { "RemoteEvent", "UnreliableRemoteEvent" } do
	local remote = Instance.new(class); remote.Parent = game:GetService("ReplicatedStorage")
	local pending, ack = false, false
	remote.OnServerEvent:Connect(function(player, ...)
		table.insert(log, class .. ":server:" .. tostring(select("#", ...)))
		remote:FireClient(player, ...)
	end)
	remote.OnClientEvent:Connect(function(...)
		local seq, gap, tail = ...
		table.insert(log, `{class}:client:{pending}:{select("#", ...)}:{seq}:{gap}:{tail}`)
		ack = true
	end)
	remote:FireServer(1, nil, "tail"); pending = true; table.insert(log, class .. ":sent")
	for _ = 1, 100 do if ack then break end; task.wait(0.01) end
	remote:Destroy()
end
return log
]],
			{ environment = fixture.runtime.globals }
		)()
	end)
	for _ = 1, 10 do
		fixture.runtime.step(0.1)
		if result ~= nil then
			break
		end
	end
	expect(binding.environment.scheduler.failures):toEqual {}
	expect(result):toEqual {
		"RemoteEvent:sent",
		"RemoteEvent:server:3",
		"RemoteEvent:client:true:3:1:nil:tail",
		"UnreliableRemoteEvent:sent",
		"UnreliableRemoteEvent:server:3",
		"UnreliableRemoteEvent:client:true:3:1:nil:tail",
	}

	Lute.chunk.load(
		[[
local e = Instance.new("ParticleEmitter"); e:Emit(); e:Emit(0); e:Emit(3); e:Clear()
for _, count in { -1, 0.5, math.huge } do assert(not pcall(function() e:Emit(count) end)) end
]],
		{ environment = fixture.runtime.globals }
	)()
	local texts: { string } = {}
	for _, diagnostic in binding.diagnostics do
		expect(diagnostic.kind):toBe "effect"
		table.insert(texts, diagnostic.text)
	end
	expect(texts):toEqual {
		"ParticleEmitter.Emit count=16",
		"ParticleEmitter.Emit count=0",
		"ParticleEmitter.Emit count=3",
		"ParticleEmitter.Clear",
	}
end)

return nil
