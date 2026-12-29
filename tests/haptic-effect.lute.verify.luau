--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"

local function fixture(own: (() -> ...unknown) -> ())
	local snapshot = Lute.fixture.load()
	local bridge = Lute.fixture.bridge(snapshot)
	own(bridge.close)
	return bridge.environment, bridge.placeEngine(), Roblox.reflectionSnapshot.library(snapshot)
end

it("haptic effects accept native waveform keys and reject non-custom edits", function(own)
	local env, engine, library = fixture(own)
	local globals: { [string]: unknown } = {
		Enum = library.Enum,
		FloatCurveKey = library.FloatCurveKey,
		Instance = { new = env.createInstance },
		workspace = engine.service "Workspace",
	}
	expect(Lute.chunk.load(require "./fixtures/haptic-effect", { environment = globals })()):toBe(true)
end)

it("a host without haptic hardware reports no motors and emits no completion", function(own)
	local env, engine, library = fixture(own)
	local service = engine.service "HapticService"
	local vibration = env.method(service, "IsVibrationSupported")
	local motor = env.method(service, "IsMotorSupported")
	for _, input in { library.Enum.UserInputType.Gamepad1, library.Enum.UserInputType.Touch } do
		expect(vibration(service, input)):toBe(false)
		expect(motor(service, input, library.Enum.VibrationMotor.Large)):toBe(false)
	end
	local effect = env.createInstance "HapticEffect"
	effect.Parent = engine.service "Workspace"
	local play = env.method(effect, "Play")
	local stop = env.method(effect, "Stop")
	play(effect)
	env.step(1)
	stop(effect)
	expect(env.signalOf(effect, "Ended").fires()):toBe(0)
end)

return nil
