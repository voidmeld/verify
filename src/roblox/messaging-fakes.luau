--!strict
local Env = require "./environment-types"
local Data = require "./message-data"

type Sub = { signal: Env.Signal, connection: Env.Connection }
local DESTROYED: Env.ObserveFilter = { operations = { "destroy" } }

local function topicName(topic: string)
	assert(type(topic) == "string" and #topic >= 1 and #topic <= 80, "messaging topic must contain 1 to 80 characters")
end

local function attach(env: Env.Environment)
	local services: { [Env.Instance]: { [string]: { Sub } } }, observing = setmetatable({}, { __mode = "ks" }), false
	env.fake(
		"MessagingService.SubscribeAsync",
		function(svc: Env.Instance, topic: string, receive: (unknown) -> ()): Env.Connection
			topicName(topic)
			assert(type(receive) == "function", "messaging callback must be a function")
			if not observing then
				observing = true
				env.observe(function(ev)
					local topics = services[ev.object]
					if topics then
						for _, subs in topics do
							for _, sub in subs do
								sub.connection:Disconnect()
							end
						end
						services[ev.object] = nil
					end
				end, DESTROYED)
			end
			local topics = services[svc] or {}
			services[svc] = topics
			local subs = topics[topic] or {}
			topics[topic] = subs
			local sig: Env.Signal = env.newSignal()
			local conn = sig:Connect(function(msg: unknown, ...: unknown)
				receive(msg)
			end)
			subs[#subs + 1] = { signal = sig, connection = conn }
			return conn
		end
	)
	env.fake("MessagingService.PublishAsync", function(svc: Env.Instance, topic: string, payload: unknown)
		topicName(topic)
		local data, sent, topics = Data.copy(payload, false), math.floor(env.now()), services[svc]
		local subs = if topics then topics[topic] else nil
		if subs == nil then
			return
		end
		for i = #subs, 1, -1 do
			local sub = subs[i]
			if not sub.connection.Connected then
				table.remove(subs, i)
				continue
			end
			env.scheduler.defer(function()
				if env.isAlive(svc) then
					sub.signal:Fire { Data = Data.copy(data, false), Sent = sent }
				end
			end)
		end
	end)
end

return { attach = attach }
