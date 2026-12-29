--!strict

local Test = require "./harness"
local asNumber = require("./brief").asNumber
local it, expect = Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"

local function scale(environment: Roblox.Environment, model: Roblox.Instance, value: number)
	environment.method(model, "ScaleTo")(model, value)
end

local function factor(environment: Roblox.Environment, model: Roblox.Instance): number
	return asNumber(environment.method(model, "GetScale")(model))
end

it("model scaling preserves pivot, nested factors, edits and clone scale", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local types = engine.datatypes
	local model = engine.newInstance "Model"
	local part = engine.newInstance "Part"
	part.Size, part.CFrame = types.Vector3.new(2, 4, 6), types.CFrame.new(10, 0, 0)
	part.PivotOffset, part.Parent = types.CFrame.new(1, 0, 0), model
	model.PrimaryPart = part
	local nested = engine.newInstance "Model"
	local child = engine.newInstance "Part"
	child.Size, child.CFrame, child.Parent = types.Vector3.new(2, 2, 2), types.CFrame.new(20, 0, 0), nested
	nested.PrimaryPart = child
	scale(engine.environment, nested, 3)
	nested.Parent = model
	scale(engine.environment, model, 2)
	expect(factor(engine.environment, model)):toBe(2)
	expect(factor(engine.environment, nested)):toBe(6)
	expect(part.Size):toBe(types.Vector3.new(4, 8, 12))
	expect(part.Position):toBe(types.Vector3.new(9, 0, 0))
	expect(child.Position):toBe(types.Vector3.new(29, 0, 0))
	expect(child.Size):toBe(types.Vector3.new(12, 12, 12))
	expect(factor(engine.environment, assert(model:Clone()))):toBe(2)
	part.Size = types.Vector3.new(10, 10, 10)
	scale(engine.environment, model, 4)
	expect(part.Size):toBe(types.Vector3.new(20, 20, 20))
	scale(engine.environment, model, 1)
	expect(part.Size):toBe(types.Vector3.new(5, 5, 5))
	expect(factor(engine.environment, nested)):toBe(3)
	scale(engine.environment, nested, 1)
	expect(child.Size):toBe(types.Vector3.new(2, 2, 2))
end)
it("model scaling distinguishes constraint geometry from motor transforms and light range", function()
	local engine = Lute.fixture.bridge().placeEngine()
	local types = engine.datatypes
	local model = engine.newInstance "Model"
	local function make(class: string, properties: { [unknown]: unknown }): Roblox.Instance
		properties.Parent = model
		return engine.environment.createInstance(class, properties)
	end
	local frame, vector = types.CFrame.new, types.Vector3.new
	local attachment = make("Attachment", { CFrame = frame(1, 2, 3) })
	local motor = make("Motor6D", { C0 = frame(1, 2, 3), Transform = frame(3, 4, 5) })
	local light = make("PointLight", { Range = 7 })
	local animation = make("AnimationConstraint", { Transform = frame(1, 2, 3), MaxForce = 6, MaxTorque = 7 })
	animation.LinearStrength, animation.AngularDamping = 5, 2
	local mesh = make("SpecialMesh", { MeshType = types.Enum.MeshType.FileMesh, Scale = vector(2, 3, 4) })
	local humanoid = make("Humanoid", { WalkSpeed = 16, JumpPower = 50 })
	local sizes, speeds = types.NumberSequence.new, types.NumberRange.new
	local emitter = make("ParticleEmitter", { Size = sizes(2), Speed = speeds(2, 4) })
	scale(engine.environment, model, 2)
	expect(attachment.CFrame):toBe(types.CFrame.new(2, 4, 6))
	expect(motor.C0):toBe(types.CFrame.new(2, 4, 6))
	expect(motor.Transform):toBe(types.CFrame.new(3, 4, 5))
	expect(light.Range):toBe(7)
	expect(animation.Transform):toBe(types.CFrame.new(2, 4, 6))
	expect(animation.MaxForce):toBe(48)
	expect(animation.MaxTorque):toBe(56)
	expect(animation.LinearStrength):toBe(5)
	expect(animation.AngularDamping):toBe(2)
	expect(mesh.Scale):toBe(types.Vector3.new(4, 6, 8))
	expect(humanoid.WalkSpeed):toBe(32)
	expect(math.abs((asNumber(humanoid.JumpPower)) - 70.71067810058594) < 0.00001):toBe(true)
	expect(emitter.Size):toBe(types.NumberSequence.new(4))
	expect(emitter.Speed):toBe(types.NumberRange.new(4, 8))
	make("HingeConstraint", {})
	expect((pcall(scale, engine.environment, model, 4))):toBe(false)
	expect(factor(engine.environment, model)):toBe(2)
	expect(attachment.CFrame):toBe(types.CFrame.new(2, 4, 6))
end)

return nil
