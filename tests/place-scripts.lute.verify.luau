--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Lute = require "../src/lute"
local Environment = require "../src/roblox/environment"
local VM = require "../src/roblox/value"
local F = require "./lib/place-fixture"
local field, method, record = F.field, F.method, F.tab
local sourceFixture = F.sourceFixture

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
