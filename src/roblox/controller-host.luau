--!strict
local Types = require "./place-types"
local Frames = require "./datatypes/cframe"
local Vectors = require "./datatypes/vector"
local Environment = require "./environment"

local function number(v: unknown): number
	assert(type(v) == "number" and math.abs(v) < math.huge, "controller requires a finite number")
	return v
end

local function simulated(engine: Types.Engine): Environment.Connection
	local env, ws, dt = engine.environment, engine.service "Workspace", engine.datatypes
	local managers: { Types.Instance } = {}
	local stepUp, rayDown = dt.Vector3.new(0, 2.5, 0), dt.Vector3.new(0, -512, 0)
	local params = dt.RaycastParams.new()
	params.FilterType, params.RespectCanCollide = dt.Enum.RaycastFilterType.Exclude, true
	local function added(obj: Environment.Object)
		if obj:IsA "ControllerManager" then
			managers[#managers + 1] = env.assertInstance(obj)
		end
	end
	for _, obj in ws:GetDescendants() do
		added(obj)
	end
	local created = env.onCreate(added)
	local conn = env.connectFirst(env.event(engine.service "RunService", "PreSimulation"), function(raw: unknown)
		local secs = number(raw)
		for _, m in table.clone(managers) do
			if not env.isAlive(m) then
				local idx = table.find(managers, m)
				if idx then
					table.remove(managers, idx)
				end
				continue
			end
			local rv, av = m.RootPart, m.ActiveController
			if not m:IsDescendantOf(ws) or rv == nil or av == nil then
				continue
			end
			local root, active = env.assertInstance(rv), env.assertInstance(av)
			if root.Anchored == true then
				continue
			end
			assert(active:IsA "GroundController" or active:IsA "AirController", "unsupported kinematic controller")
			local frame, dir = Frames.expect(root.CFrame, 1), Vectors.expect3(m.MovingDirection, 1)
			local vel = dt.Vector3.new(dir.X, 0, dir.Z) * (number(m.BaseMoveSpeed) * number(active.MoveSpeedFactor))
			local dest = frame.Position + vel * secs
			if m.GroundSensor ~= nil then
				local sensor = env.assertInstance(m.GroundSensor)
				if sensor.UpdateType == dt.Enum.SensorUpdateType.OnRead then
					params.FilterDescendantsInstances = { assert(m.Parent) }
					local hit = env.method(ws, "Raycast")(ws, dest + stepUp, rayDown, params)
					if hit ~= nil then
						local pos = Vectors.expect3(Environment.read(hit, "Position"), 1)
						env.poke(sensor, "SensedPart", Environment.read(hit, "Instance"))
						env.poke(sensor, "HitNormal", Environment.read(hit, "Normal"))
						env.poke(sensor, "HitFrame", dt.CFrame.new(pos))
						if active:IsA "GroundController" then
							dest = dt.Vector3.new(dest.X, pos.Y + number(active.GroundOffset), dest.Z)
						end
					else
						env.poke(sensor, "SensedPart", nil)
					end
				end
			end
			env.poke(root, "AssemblyLinearVelocity", vel)
			local model = m.Parent
			assert(model ~= nil and model:IsA "Model", "controller requires a model")
			local pivot = Frames.expect(env.method(model, "GetPivot")(model), 1)
			env.method(model, "PivotTo")(model, pivot + (dest - frame.Position))
		end
	end)
	return {
		Connected = true,
		Disconnect = function(self: Environment.Connection)
			self.Connected = false
			conn:Disconnect()
			created:Disconnect()
			table.clear(managers)
		end,
	}
end

return { simulated = simulated }
