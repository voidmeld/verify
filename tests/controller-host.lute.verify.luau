--!strict

local Test = require "./harness"
local PF = require "./lib/place-fixture"

local Roblox = require "../src/roblox"

local function rig(own: PF.Own)
	local engine, env, types = PF.engine(own)
	local runtime = PF.plainRuntime(engine)
	local motion = Roblox.controllerHost.simulated(engine)
	own(function()
		motion:Disconnect()
	end)
	local model = env.createInstance("Model", { Parent = engine.service "Workspace" })
	local root = env.createInstance("Part", { Name = "Root", Parent = model })
	model.PrimaryPart = root
	local controller = env.createInstance "GroundController"
	local manager = env.createInstance("ControllerManager", {
		RootPart = root,
		ActiveController = controller,
		Parent = model,
	})
	return { engine = engine, types = types, runtime = runtime, motion = motion, root = root }, controller, manager
end

Test.it("opt-in controller motion follows the configured direction and stops on disconnect", function(own)
	local world, controller, manager = rig(own)
	local runtime, root, vector = world.runtime, world.root, world.types.Vector3.new
	root.CFrame = world.types.CFrame.new(2, 3, 4)
	controller.MoveSpeedFactor = 0.5
	manager.BaseMoveSpeed, manager.MovingDirection = 12, vector(0, 0, 1)
	runtime.step(0.5)
	Test.expect(root.Position):toEqual(vector(2, 3, 7))
	Test.expect(root.AssemblyLinearVelocity):toEqual(vector(0, 0, 6))
	root.Anchored = true
	runtime.step(0.5)
	Test.expect(root.Position):toEqual(vector(2, 3, 7))
	root.Anchored = false
	world.motion:Disconnect()
	runtime.step(0.5)
	Test.expect(root.Position):toEqual(vector(2, 3, 7))
	Test.expect(world.motion.Connected):toBe(false)
end)

Test.it("controller floor sensing uses the host raycast and preserves manual sensors", function(own)
	local world, controller, manager = rig(own)
	local engine, runtime, types, root = world.engine, world.runtime, world.types, world.root
	local vector = types.Vector3.new
	local ground = engine.newInstance "Part"
	ground.Parent = engine.service "Workspace"
	local sensor = engine.newInstance "ControllerPartSensor"
	sensor.UpdateType = types.Enum.SensorUpdateType.OnRead
	controller.GroundOffset, controller.MoveSpeedFactor = 3, 1
	manager.GroundSensor, manager.BaseMoveSpeed, manager.MovingDirection = sensor, 10, types.Vector3.zero
	local origins = {}
	engine.environment.fake("Workspace.Raycast", function(_, origin)
		table.insert(origins, origin)
		return { Instance = ground, Position = vector(0, 8, 0), Normal = types.Vector3.yAxis }
	end)
	runtime.step(0.1)
	Test.expect(root.Position):toEqual(vector(0, 11, 0))
	Test.expect(sensor.SensedPart):toBe(ground)
	Test.expect(origins[1]):toEqual(vector(0, 2.5, 0))
	sensor.UpdateType = types.Enum.SensorUpdateType.Manual
	engine.environment.poke(sensor, "SensedPart", nil)
	runtime.step(0.1)
	Test.expect(sensor.SensedPart):toBeNil()
end)

return nil
