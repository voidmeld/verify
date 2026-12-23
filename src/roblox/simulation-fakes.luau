--!strict
local Types = require "./place-types"
local Environment = require "./environment"
local Enums = require "./datatypes/enum"
local Datatypes = require "./datatypes"

type Binding = {
	next: number,
	period: number,
	priority: number,
	signal: Environment.Signal<number>,
	connection: Environment.Connection,
}
local FREQS = { 1, 5, 10, 15, 30, 60 }
local function byPriority(a: Binding, b: Binding): boolean
	return a.priority < b.priority
end

local function create(engine: Types.Engine)
	local env, bindings: { Binding }, now, listening = engine.environment, {}, 0, false
	local rates: { [unknown]: number } = {}
	for _, v in FREQS do
		rates[engine.datatypes.Enum.StepFrequency["Hz" .. tostring(v)]] = v
	end
	local function step(raw: unknown)
		assert(type(raw) == "number", "simulation step requires seconds")
		now += raw
		while true do
			local nextAt = math.huge
			for _, b in bindings do
				if b.connection.Connected then
					nextAt = math.min(nextAt, b.next)
				end
			end
			if nextAt > now + 1e-9 then
				break
			end
			local due: { Binding } = {}
			for _, b in bindings do
				if b.connection.Connected and math.abs(b.next - nextAt) < 1e-9 then
					due[#due + 1] = b
				end
			end
			table.sort(due, byPriority)
			for _, b in due do
				b.next += b.period
				if b.connection.Connected then
					b.signal:Fire(b.period)
				end
			end
		end
	end
	return function(
		_: Types.Instance,
		callback: (number) -> (),
		frequency: unknown,
		priority: number?
	): Environment.Connection
		assert(
			env.propertyOf(engine.service "Workspace", "UseFixedSimulation")
				== engine.datatypes.Enum.RolloutState.Enabled,
			"BindToSimulation requires fixed simulation"
		)
		assert(type(callback) == "function", "simulation callback must be a function")
		local rate = 30
		if frequency ~= nil then
			assert(
				Enums.isItem(frequency) and Datatypes.enumType(frequency) == "StepFrequency",
				"simulation frequency must be a StepFrequency"
			)
			rate = assert(rates[frequency], "unsupported simulation frequency")
		end
		local order = priority or 2000
		assert(order % 1 == 0 and math.abs(order) < math.huge, "simulation priority must be a finite integer")
		if not listening then
			listening = true
			env.connectFirst(env.event(engine.service "RunService", "PreSimulation"), step)
		end
		local signal: Environment.Signal<number> = env.newSignal()
		local conn = signal:Connect(callback)
		bindings[#bindings + 1] =
			{ next = now + 1 / rate, period = 1 / rate, priority = order, signal = signal, connection = conn }
		return conn
	end
end

return { create = create }
