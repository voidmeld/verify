--!strict
local Types = require "./place-types"
local Environment = require "./environment"
local Vectors = require "./datatypes/vector"
type Inst = Types.Instance
type Vec = Vectors.Vector3Value
export type Options = { player: Inst, visible: (Inst, Vec, Vec) -> boolean }

local function nonneg(v: unknown, msg: string): number
	assert(type(v) == "number" and v >= 0 and v < math.huge, msg)
	return v
end

local function simulated(engine: Types.Engine, options: Options): Environment.Connection
	local env, ws, svc = engine.environment, engine.service "Workspace", engine.service "ProximityPromptService"
	local prompts: { Inst }, shown: { [Inst]: boolean }, holds: { [Inst]: { triggered: boolean, holding: boolean } }, connected =
		{}, {}, {}, true
	local function added(obj: Environment.Object)
		if obj:IsA "ProximityPrompt" then
			prompts[#prompts + 1] = env.assertInstance(obj)
		end
	end
	for _, obj in ws:GetDescendants() do
		added(obj)
	end
	local created = env.onCreate(added)
	local function point(obj: Inst): Vec?
		if obj:IsA "Attachment" then
			return Vectors.expect3(obj.WorldPosition, 1)
		elseif obj:IsA "BasePart" then
			return Vectors.expect3(obj.Position, 1)
		elseif obj:IsA "Model" and obj.PrimaryPart ~= nil then
			return Vectors.expect3(env.assertInstance(obj.PrimaryPart).Position, 1)
		end
		return nil
	end
	local function emit(p: Inst, ev: string)
		if env.isAlive(p) then
			env.fire(p, ev, options.player)
		end
		local sev = if ev == "Triggered"
			then "PromptTriggered"
			elseif ev == "TriggerEnded" then "PromptTriggerEnded"
			else ev
		env.fire(svc, sev, p, options.player)
	end
	local function cancel(p: Inst)
		local hold = holds[p]
		if hold ~= nil then
			holds[p] = nil
			if hold.holding then
				emit(p, "PromptButtonHoldEnded")
			end
			if hold.triggered then
				emit(p, "TriggerEnded")
			end
		end
	end
	local function eligible(p: Inst): boolean
		if
			not (connected and env.isAlive(p) and p:IsDescendantOf(ws) and svc.Enabled == true and p.Enabled == true)
		then
			return false
		end
		local cv, par = options.player.Character, p.Parent
		local root = if cv ~= nil then env.assertInstance(cv):FindFirstChild "HumanoidRootPart" else nil
		local orig, targ = if root ~= nil then point(root) else nil, if par ~= nil then point(par) else nil
		if orig == nil or targ == nil then
			return false
		end
		local range = nonneg(p.MaxActivationDistance, "prompt range must be finite and nonnegative")
		local x, y, z = orig.X - targ.X, orig.Y - targ.Y, orig.Z - targ.Z
		return math.sqrt(x * x + y * y + z * z) <= range and options.visible(p, orig, targ)
	end
	local function refresh()
		local kb = engine.datatypes.Enum.ProximityPromptInputType.Keyboard
		for _, p in prompts do
			local ok = eligible(p)
			if ok and not shown[p] then
				shown[p] = true
				env.fire(p, "PromptShown", kb)
				env.fire(svc, "PromptShown", p, kb)
			elseif not ok and shown[p] then
				shown[p] = nil
				cancel(p)
				if env.isAlive(p) then
					env.fire(p, "PromptHidden")
				end
				env.fire(svc, "PromptHidden", p)
			end
		end
	end
	local function begin(p: Inst)
		refresh()
		if not shown[p] or holds[p] ~= nil then
			return
		end
		local dur = nonneg(p.HoldDuration, "prompt hold must be finite and nonnegative")
		local started = { triggered = false, holding = dur > 0 }
		holds[p] = started
		if dur > 0 then
			emit(p, "PromptButtonHoldBegan")
		end
		env.scheduler.delay(dur, function()
			if holds[p] == started and eligible(p) then
				started.triggered = true
				emit(p, "Triggered")
			end
		end)
	end
	env.fake("ProximityPrompt.InputHoldBegin", begin)
	env.fake("ProximityPrompt.InputHoldEnd", cancel)
	local input = engine.service "UserInputService"
	local began = env.connectFirst(env.event(input, "InputBegan"), function(val: unknown, proc: unknown)
		if proc == true then
			return
		end
		refresh()
		local key = Environment.read(val, "KeyCode")
		for _, p in prompts do
			if shown[p] and p.KeyboardKeyCode == key then
				begin(p)
			end
		end
	end)
	local ended = env.connectFirst(env.event(input, "InputEnded"), function(val: unknown)
		local key = Environment.read(val, "KeyCode")
		for _, p in prompts do
			if env.isAlive(p) and p.KeyboardKeyCode == key then
				cancel(p)
			end
		end
	end)
	local hb = env.connectFirst(env.event(engine.service "RunService", "Heartbeat"), refresh)
	return {
		Connected = true,
		Disconnect = function(self: Environment.Connection)
			self.Connected, connected = false, false
			refresh()
			created:Disconnect()
			began:Disconnect()
			ended:Disconnect()
			hb:Disconnect()
		end,
	}
end

return { simulated = simulated }
