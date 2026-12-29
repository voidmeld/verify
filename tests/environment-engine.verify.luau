--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local counter = require("./lib/place-fixture").counter
local Environment = require "../src/roblox/environment"
local Adapter = require "../src/roblox/environment-engine"
local Datatypes = require "../src/roblox/datatypes"

type SceneConnection = { Disconnect: (self: SceneConnection) -> () }
type SceneSignal<A... = ...unknown> = {
	Connect: (self: SceneSignal<A...>, handler: (A...) -> ()) -> SceneConnection,
}
type SceneEngine = {
	read readProperty: ((object: unknown, key: string) -> unknown)?,
	read writeProperty: ((object: unknown, key: string, value: unknown) -> ())?,
	read heartbeat: SceneSignal<number>,
	read phase: ((name: string, priority: number?) -> SceneSignal<number>)?,
	read clock: () -> number,
}

describe("environment engine adapter", function()
	it("fits a scene engine type with optional property access and frame phases", function()
		local environment = Environment.create()
		local engine: SceneEngine = Adapter.create(environment)
		expect({ engine.readProperty, engine.writeProperty, engine.phase }):toEqual {}
		environment.step(0.5)
		expect(engine.clock()):toBe(0.5)
	end)
	it("runs a Once listener a single time and lets it be disconnected first", function()
		local env = Environment.create()
		local signal = env.newSignal()
		local call, calls = counter()
		local connection = signal:Once(call)
		local skip, skipped = counter()
		signal:Once(skip):Disconnect()
		expect(connection.Connected):toEqual(true)
		signal:Fire()
		signal:Fire()
		env.step(0.1)
		expect(calls()):toEqual(1)
		expect(skipped()):toEqual(0)
		expect(connection.Connected):toEqual(false)
	end)
	it("preserves instance and signal identity with live mutations", function()
		local env = Environment.create()
		local engine = Adapter.create(env)
		local object = engine.new "Part"
		expect(Environment.isInstance(object)):toEqual(true)
		expect(engine.heartbeat == env.heartbeat):toEqual(true)
		local changed = engine.propertyChanged(object, "Name")
		expect(changed == (object:GetPropertyChangedSignal "Name")):toEqual(true)
		local call, calls = counter()
		local connection = changed:Connect(call)
		object.Name = "renamed"
		expect(calls()):toEqual(1)
		env.step(0.5)
		expect(engine.clock()):toEqual(0.5)
		connection:Disconnect()
		engine.destroy(object)
		expect(env.liveObjects()):toEqual(0)
		expect(env.liveConnections()):toEqual(0)
	end)
	it("dispatches through the methods of any instance-shaped value", function()
		local env = Environment.create()
		local engine = Adapter.create(env)
		local real = engine.new "Folder"
		local calls: { string } = {}
		local proxy = {
			Destroy = function(_self: unknown)
				table.insert(calls, "Destroy")
			end,
			GetPropertyChangedSignal = function(_self: unknown, property: string)
				table.insert(calls, property)
				return real:GetPropertyChangedSignal(property)
			end,
		}
		engine.destroy(proxy)
		expect(engine.propertyChanged(proxy, "Name")):toBeTruthy()
		expect(calls):toEqual { "Destroy", "Name" }
	end)
	it("normalizes default and supplied datatype libraries", function()
		local env = Environment.create()
		local engine = Adapter.create(env, {
			typeName = Environment.typeName,
			datatypes = {
				Vector2 = { new = Datatypes.Vector2.new },
				Vector3 = { new = Datatypes.Vector3.new },
				Color3 = { new = Datatypes.Color3.new },
				UDim = { new = Datatypes.UDim.new },
				UDim2 = { new = Datatypes.UDim2.new },
				CFrame = { new = Datatypes.CFrame.new },
			},
		})
		local vector = engine.datatypes.Vector3
		local frame = engine.datatypes.CFrame
		local read = engine.readCFrame
		assert(vector and frame and read)
		local value = frame(vector(2, 3, 4), { 1, 0, 0, 0, 1, 0, 0, 0, 1 })
		local x, y, z, rotation = read(value)
		expect({ x, y, z }):toEqual { 2, 3, 4 }
		expect(rotation):toEqual { 1, 0, 0, 0, 1, 0, 0, 0, 1 }
		expect(engine.typeName(value)):toEqual "CFrame"
		expect((pcall(frame, vector(0, 0, 0), {}))):toEqual(false)
	end)
end)

return nil
