--!strict
local Env = require "./environment-types"
local Datatypes = require "./datatypes"
local Enum = require "./datatypes/enum"

local function noop() end
local function requireEnum(v: unknown, family: string)
	assert(Enum.isItem(v) and Enum.enumType(v) == family, "expected Enum." .. family)
end

local function attach(env: Env.Environment)
	env.fake("HapticEffect.Play", noop)
	env.fake("HapticEffect.Stop", noop)
	env.fake("HapticEffect.SetWaveformKeys", function(effect: Env.Instance, keys: { unknown })
		assert(tostring(effect.Type) == "Enum.HapticEffectType.Custom", "Cannot modify non-custom haptic effect!")
		assert(type(keys) == "table", "HapticEffect:SetWaveformKeys expects an array")
		for _, k in keys do
			assert(Datatypes.typeof(k) == "FloatCurveKey", "Variant cast failed")
		end
	end)
	env.fake("HapticService.IsVibrationSupported", function(_: Env.Instance, input: unknown): boolean
		requireEnum(input, "UserInputType")
		return false
	end)
	env.fake("HapticService.IsMotorSupported", function(_: Env.Instance, input: unknown, motor: unknown): boolean
		requireEnum(input, "UserInputType")
		requireEnum(motor, "VibrationMotor")
		return false
	end)
end

return { attach = attach }
