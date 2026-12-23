--!strict
local D = require "./datatypes"
local Env = require "./environment-types"
local Transition = require "./ui-style-transition"

type Inst = Env.Instance
type Entry = {
	target: Inst,
	goal: { [string]: unknown },
	origins: { [string]: unknown },
	timing: Transition.Timing,
	elapsed: number,
}

local DESTROYED: Env.ObserveFilter = { operations = { "destroy" } }
local WEAK = { __mode = "ks" }
local SETTLED = 1e-6

local function attach(env: Env.Environment)
	local State = D.Enum.PlaybackState
	env.fake("TweenService.GetValue", function(_: Inst, alpha: number, style: D.EnumMember, dir: D.EnumMember): number
		assert(style:IsA "EasingStyle", "TweenService:GetValue requires EasingStyle")
		assert(dir:IsA "EasingDirection", "TweenService:GetValue requires EasingDirection")
		return Transition.ease(alpha, style.Name, dir.Name)
	end)
	local entries: { [Inst]: Entry }, active: { [Inst]: boolean } = setmetatable({}, WEAK), {}
	local hb: Env.Connection?, observing = nil, false
	local function idle()
		if next(active) == nil and hb then
			hb:Disconnect()
			hb = nil
		end
	end
	local function settle(tw: Inst, state: unknown)
		active[tw] = nil
		env.poke(tw, "PlaybackState", state)
		env.fire(tw, "Completed", state)
	end
	local function advance(dt: number)
		for tw in table.clone(active) do
			local e = entries[tw]
			if e == nil or not env.isAlive(tw) or not env.isAlive(e.target) then
				active[tw] = nil
				continue
			end
			e.elapsed += dt
			local t = e.timing
			if e.elapsed + SETTLED >= t.delay + t.time then
				for k, v in e.goal do
					e.target[k] = v
				end
				settle(tw, State.Completed)
			elseif e.elapsed + SETTLED >= t.delay then
				env.poke(tw, "PlaybackState", State.Playing)
				local a = Transition.ease(math.max(0, e.elapsed - t.delay) / t.time, t.style, t.direction)
				for k, v in e.goal do
					local nv = Transition.interpolate(e.origins[k], v, a)
					if e.target[k] ~= nv then
						e.target[k] = nv
					end
				end
			end
		end
		idle()
	end
	env.fake(
		"TweenService.Create",
		function(_: Inst, target: Inst, info: D.TweenInfoValue, goal: { [string]: unknown }): Inst
			assert(D.typeName(info) == "TweenInfo", "TweenService:Create requires TweenInfo")
			assert(type(goal) == "table", "TweenService:Create requires a goal table")
			assert(
				info.RepeatCount == 0 and not info.Reverses,
				"the double supports tweens without repeats or reversal"
			)
			for k in goal do
				assert(type(k) == "string", "TweenService:Create goal keys must be property names")
			end
			local tw = env.createEngineInstance "Tween"
			env.poke(tw, "Instance", target)
			env.poke(tw, "TweenInfo", info)
			entries[tw] = {
				target = target,
				goal = table.clone(goal),
				origins = {},
				timing = assert(Transition.timing(info)),
				elapsed = 0,
			}
			return tw
		end
	)
	env.fake("TweenBase.Play", function(tw: Inst)
		local e = assert(entries[tw], "the tween was not created by TweenService:Create")
		if active[tw] then
			return
		end
		if tw.PlaybackState == State.Completed or tw.PlaybackState == State.Cancelled then
			e.elapsed = 0
		end
		if tw.PlaybackState ~= State.Paused then
			for k in e.goal do
				e.origins[k] = e.target[k]
			end
		end
		if not observing then
			observing = true
			env.observe(function(ev)
				if active[ev.object] then
					active[ev.object] = nil
					idle()
				end
			end, DESTROYED)
		end
		active[tw] = true
		env.poke(tw, "PlaybackState", if e.elapsed + SETTLED < e.timing.delay then State.Delayed else State.Playing)
		hb = hb or env.tweens:Connect(advance)
	end)
	env.fake("TweenBase.Pause", function(tw: Inst)
		if active[tw] and tw.PlaybackState == State.Playing then
			active[tw] = nil
			env.poke(tw, "PlaybackState", State.Paused)
			idle()
		end
	end)
	env.fake("TweenBase.Cancel", function(tw: Inst)
		local e = entries[tw]
		if e ~= nil and (active[tw] or tw.PlaybackState == State.Paused) then
			e.elapsed = 0
			settle(tw, State.Cancelled)
			idle()
		end
	end)
end

return { attach = attach }
