--!strict
local Environment = require "./environment"
local Types = require "./place-types"

type Instance = Environment.Instance
local WEAK_K = { __mode = "ks" }

local function create(eng: Types.Engine, rt: Types.ServiceRuntime, announces: boolean): { [string]: unknown }
	local env = eng.environment
	local announced: { [Instance]: boolean } = {}
	setmetatable(announced, WEAK_K)
	local function fireTag(o: Instance, tag: string, on: boolean)
		local sig = (if on then rt.tagAdded else rt.tagRemoved)[tag]
		if sig then
			sig:Fire(o)
		end
	end
	if announces then
		announced[eng.game] = true
		for _, o in eng.game:GetDescendants() do
			announced[o] = true
		end
		local function notify(o: Instance, on: boolean)
			announced[o] = if on then true else nil
			for _, tag in env.tagsOf(o) do
				fireTag(o, tag, on)
			end
		end
		local c1 = eng.game.DescendantAdded:Connect(function(o)
			notify(o, true)
		end)
		local c2 = env.connectFirst(eng.game.DescendantRemoving, function(v: unknown)
			notify(env.assertInstance(v), false)
		end)
		local c3 = env.tagChanged:Connect(function(o, tag, on)
			if announced[o] then
				fireTag(o, tag, on)
			end
		end)
		table.insert(rt.closeHandlers, function()
			c1:Disconnect()
			c2:Disconnect()
			c3:Disconnect()
			for _, m in { rt.tagAdded, rt.tagRemoved } do
				for _, s in m do
					s:DisconnectAll()
				end
				table.clear(m)
			end
			table.clear(announced)
		end)
	end
	local function tagSignal(map: { [string]: Environment.Signal })
		return function(_s: Instance, tag: string): unknown
			local s = map[tag] or env.newSignal()
			map[tag] = s
			return s
		end
	end
	local function tagOp(on: boolean)
		return function(_s: Instance, o: Instance, tag: string)
			env.setTag(o, tag, on)
		end
	end
	return {
		AddTag = tagOp(true),
		RemoveTag = tagOp(false),
		HasTag = function(_s: Instance, o: Instance, tag: string): boolean
			return env.hasTag(o, tag)
		end,
		GetTagged = function(_s: Instance, tag: string): { Instance }
			local out: { Instance } = {}
			if (announced[eng.game] or not announces) and env.hasTag(eng.game, tag) then
				out[1] = eng.game
			end
			for _, o in eng.game:GetDescendants() do
				if (announced[o] or not announces) and env.hasTag(o, tag) then
					out[#out + 1] = o
				end
			end
			return out
		end,
		GetInstanceAddedSignal = tagSignal(rt.tagAdded),
		GetInstanceRemovedSignal = tagSignal(rt.tagRemoved),
	}
end

return { create = create }
