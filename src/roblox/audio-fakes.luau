--!strict
local Env = require "./environment-types"
local Hidden = require "./hidden-state"

type Inst = Env.Instance
type Curve = { [number]: number }

local DESTROYED: Env.ObserveFilter = { operations = { "destroy" } }
local SEEKING: Env.ObserveFilter = { operations = { "setProperty" }, members = { "TimePosition" } }
local AUDIO_CLASSES = { "AudioPlayer", "AudioTextToSpeech" }
local attachCurves = Hidden.registry<<Curve>>("distance attenuation", function(c: Curve): Curve
	return table.clone(c)
end)

local function attach(env: Env.Environment)
	local seeks: { [Inst]: number }, active: { [Inst]: number }, hb: Env.Connection? =
		setmetatable({}, { __mode = "ks" }), {}, nil
	local function idle()
		if next(active) == nil and hb then
			hb:Disconnect()
			hb = nil
		end
	end
	local function playing(s: Inst, v: boolean)
		env.poke(s, "Playing", v)
		env.poke(s, "IsPlaying", v)
		env.poke(s, "IsPaused", not v)
	end
	local function start(s: Inst)
		playing(s, true)
		active[s] = active[s] or 0
		if hb then
			return
		end
		hb = env.heartbeat:Connect(function(dt: number)
			for obj, loops in table.clone(active) do
				if not env.isAlive(obj) or obj.Playing ~= true then
					active[obj] = nil
					continue
				end
				local cur, spd, len = obj.TimePosition, obj.PlaybackSpeed, obj.TimeLength
				assert(type(cur) == "number" and type(spd) == "number" and type(len) == "number")
				local pos = cur + dt * spd
				if len > 0 and pos >= len then
					if obj.Looped == true then
						local count = math.floor(pos / len)
						pos, active[obj] = pos % len, loops + count
						for i = 1, count do
							env.fire(obj, "DidLoop", obj.SoundId, loops + i)
						end
					else
						active[obj] = nil
						playing(obj, false)
						env.poke(obj, "TimePosition", 0)
						env.fire(obj, "Ended", obj.SoundId)
						continue
					end
				end
				env.poke(obj, "TimePosition", pos)
			end
			idle()
		end)
	end
	local firstSound: Env.Connection
	firstSound = env.onCreate(function(obj)
		if not env.isA(obj, "Sound") then
			return
		end
		firstSound:Disconnect()
		env.observe(function(ev)
			if ev.object:IsA "Sound" and type(ev.value) == "number" and not ev.injected then
				seeks[ev.object] = ev.value
			end
		end, SEEKING)
		env.observe(function(ev)
			if active[ev.object] ~= nil then
				active[ev.object] = nil
				idle()
			end
		end, DESTROYED)
	end)
	env.fake("Sound.Play", function(s: Inst)
		env.poke(s, "TimePosition", seeks[s] or 0)
		start(s)
		env.fire(s, "Played", s.SoundId)
	end)
	env.fake("Sound.Resume", function(s: Inst)
		start(s)
		env.fire(s, "Resumed", s.SoundId)
	end)
	local function halt(s: Inst, reset: boolean, ev: string)
		playing(s, false)
		if reset then
			env.poke(s, "TimePosition", 0)
		end
		active[s] = nil
		idle()
		env.fire(s, ev, s.SoundId)
	end
	env.fake("Sound.Pause", function(s: Inst)
		halt(s, false, "Paused")
	end)
	env.fake("Sound.Stop", function(s: Inst)
		halt(s, true, "Stopped")
	end)
	for _, cls in AUDIO_CLASSES do
		local isPlayer = cls == "AudioPlayer"
		env.fake(cls .. ".Play", function(p: Inst, at: number?)
			assert(at == nil, "unsupported: scheduled audio playback")
			env.poke(p, "IsPlaying", isPlayer or env.propertyOf(p, "IsLoaded") == true)
		end)
		env.fake(cls .. (if isPlayer then ".Stop" else ".Pause"), function(p: Inst, at: number?)
			assert(at == nil, "unsupported: scheduled audio playback")
			env.poke(p, "IsPlaying", false)
		end)
	end
	local curves = attachCurves(env)
	env.fake("AudioEmitter.SetDistanceAttenuation", function(obj: Inst, curve: { [unknown]: unknown }?)
		local out: Curve, count = {}, 0
		for d, v in curve or {} do
			assert(type(d) == "number", "AudioEmitter:SetDistanceAttenuation: numeric key expected.")
			assert(type(v) == "number", "AudioEmitter:SetDistanceAttenuation: numeric volume expected.")
			assert(d * 0 == 0, "distance must be finite")
			assert(v * 0 == 0, "volume must be finite")
			count += 1
			assert(count <= 400, "distance attenuation supports at most 400 points")
			out[math.max(0, d)] = math.clamp(v, 0, 1)
		end
		curves[obj] = out
		env.hiddenChanged(obj, "distance attenuation")
	end)
	env.fake("AudioEmitter.GetDistanceAttenuation", function(obj: Inst): Curve
		return table.clone(curves[obj] or {})
	end)
	env.onClone(function(src: Inst, copy: Inst)
		if curves[src] ~= nil then
			curves[copy] = table.clone(curves[src])
		end
	end)
end

return { attach = attach }
