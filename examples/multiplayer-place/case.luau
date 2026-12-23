--!strict

local Core = require "../../src/core"
local Order = require "./order"
local Probe = require "./probe"

local SETTLE, STEP = 0.5, 0.25
local S, C1, C2 = "server", "client-1", "client-2"
local ARGUMENTS = string.split(
	"table,local instance,instance key,boolean key,EnumItem key,Vector3 key,Vector2 key,Color3 key,CFrame key,UDim key,UDim2 key,BrickColor key,NumberRange key,Rect key,Font key,Ray key,Vector3int16 key,Vector2int16 key,player",
	","
)
local UNMODELLED = string.split(
	"mixed table,table with a gap,numeric dictionary,function in an array,fraction key,table key,function key,thread key,buffer key",
	","
)

return function(sleep: (number) -> (), measuring: boolean): Core.NamedCase
	return {
		id = "multiplayer-place",
		name = "two clients observe one place",
		timeoutSeconds = 90,
		run = function(context: Core.Context)
			local rows: { string } = {}
			local function ask(actor: string, name: string, value: unknown): string
				local ok, ans = pcall(function(): string
					return context:perform(actor, Probe.operation, { name = name, value = value })
				end)
				return if ok then ans else "failed: " .. tostring(ans)
			end
			local function note(label: string, value: string)
				table.insert(rows, label .. "\t" .. value)
			end
			local function see(label: string, actor: string, name: string, value: unknown)
				note(label, ask(actor, name, value))
			end
			local function sees(actor: string, pairs: { string })
				for i = 1, #pairs, 2 do
					see(pairs[i], actor, pairs[i + 1], nil)
				end
			end
			local function act(actor: string, name: string, value: unknown, wait: number?)
				ask(actor, name, value)
				sleep(wait or SETTLE)
			end
			local function after(a: string, n: string, v: unknown, label: string, sa: string, sn: string, sv: unknown)
				act(a, n, v)
				see(label, sa, sn, sv)
			end
			local function beats(label: string, actor: string)
				sleep(SETTLE)
				ask(actor, "script beats", nil)
				sleep(STEP)
				see("script " .. label, actor, "script beats", nil)
			end

			local n1, n2 = ask(C1, "identity", nil), ask(C2, "identity", nil)
			note("clients have different players", tostring(n1 ~= n2))
			see("another player on a client", C1, "isolation", nil)
			see("client containers on the server", S, "containers", n1)

			act(C1, "fire", "hello")
			note("server event sender", tostring(ask(S, "received", nil) == n1 .. " sent hello"))
			see("events before a reply", C2, "received", nil)
			sees(C1, { "score changes of one frame", "scores", "reply to the sender", "received" })
			after(S, "announce", "all", "announcement on client 1", C1, "received", nil)
			see("announcement on client 2", C2, "received", nil)

			for _, k in { "stored", "destroyed" } do
				after(S, "announce gap", k, k .. " instance in an array", C1, "received", nil)
			end
			ask(C2, "received", nil)

			for _, st in Order.STEPS do
				act(S, "order", st, STEP)
				see("order of " .. st, C1, "traced", nil)
				if string.find(st, "ReplicatedFirst", 1, true) then
					see("ReplicatedFirst when " .. st, C1, "first tree", nil)
				end
			end
			see("held copy that left ReplicatedFirst", C1, "first copy", nil)

			for _, k in ARGUMENTS do
				see("argument " .. k, C1, "argument", k)
			end
			if measuring then
				for _, k in UNMODELLED do
					see("unmodelled " .. k, C1, "argument", k)
				end
			end
			see("invocation result", C1, "invoke", "ping")
			see("invocation error", C1, "invoke", "fail")
			ask(S, "answer later", nil)
			see("invocation before a callback", C1, "late", nil)
			see("client invocation result", S, "invoke", { name = n2, value = "ping" })
			see("client invocation error", S, "invoke", { name = n2, value = "fail" })
			after(S, "queue", nil, "log of three dropped events", C1, "dropped", "Loose")
			see("events before a listener", C1, "listen", nil)
			after(S, "drop", "Shy 9", "log of nine dropped events", C2, "dropped", "Shy")
			see("dropped events after a listener", C2, "glance", nil)
			after(S, "drop", "Shy 9", "log after a listener left", C2, "dropped", "Shy")
			after(C1, "flood", 3, "log of dropped events on the server", S, "dropped", "Loose")
			after(S, "drop", "Flood 261", "log of a full queue", C1, "dropped", "Flood")

			act(C1, "scribble", 99)
			for _, p in { { "the server", S }, { "the other client", C2 }, { "its client", C1 } } do
				see("local change on " .. p[1], p[2], "score", nil)
			end
			see("local instance on the other client", C2, "scribbled", nil)
			after(S, "set score", 5, "server change over a local change", C1, "score", nil)

			after(S, "crate", "create", "parent before children", C2, "crates", nil)
			act(S, "crate", "store")
			sees(C2, { "crate in ServerStorage", "crate parent", "events of a stored crate", "crates" })
			act(S, "crate", "return")
			sees(C2, { "events of a returned crate", "crates", "instances of a returned crate", "distinct crates" })
			act(S, "crate", "destroy")
			sees(C2, { "crate after Destroy", "crate parent", "events of a destroyed crate", "crates" })

			act(S, "crate", "create")
			ask(C2, "crates", nil)
			act(S, "crate", "store")
			after(S, "crate", "destroy", "events of a crate destroyed in storage", C2, "crates", nil)
			ask(S, "nest", nil)
			act(S, "first", nil)
			sees(C2, { "late changes in ReplicatedFirst", "first", "instances nested in one frame", "nested" })
			for _, hold in { "drop", "hold" } do
				after(S, "parcel", "create", "mark parcel " .. hold, C2, "mark parcel", hold)
				after(S, "parcel", "store", "parcel in ServerStorage " .. hold, C2, "parcel", nil)
				if hold == "hold" then
					see("held parcel in ServerStorage", C2, "held parcel", nil)
				end
				after(S, "parcel", "return", "returned parcel " .. hold, C2, "parcel", nil)
			end
			see("held parcel after its return", C2, "held parcel", nil)
			act(S, "parcel", "store")
			after(S, "parcel", "change", "held parcel changed in storage", C2, "held parcel", nil)
			after(S, "parcel", "return", "parcel changed in storage", C2, "parcel", nil)

			see("server order of a first spawn", S, "spawn order", n1)
			see("local interface made before the first spawn", C1, "interface before spawn", nil)
			see("starter copies on the server", S, "copies", n1)
			see("starter copies on their client", C1, "copies", nil)
			after(S, "tag copies", n1, "starter copies after a server change", C1, "copies", nil)
			after(S, "interface", n1, "server interface on its owner", C1, "server interface", nil)
			see("server interface on the other client", C2, "server interface", nil)

			see("position before a move", S, "shifted", n1)
			after(C1, "shift", "own", "own character moved by its client", S, "shifted", n1)
			after(C2, "shift", "other", "character moved by another client", S, "shifted", n1)
			ask(C1, "anchor", "on")
			after(C1, "shift", "own", "character moved while its client anchors it", S, "shifted", n1)
			after(C1, "anchor", "off", "character after its client released it", S, "shifted", n1)
			local before = tonumber(ask(S, "where", n1)) or 0
			act(C1, "walk", "start", 1)
			act(S, "teleport", n1, 1)
			for _, a in { S, C1, C2 } do
				note(
					"walking player after a teleport on " .. a,
					tostring((tonumber(ask(a, "where", n1)) or 0) - before > 1000)
				)
			end
			act(C1, "walk", "stop", 1)
			local final = tonumber(ask(S, "where", n1)) or 0
			for _, a in { C1, C2 } do
				note(
					"player who stopped, on " .. a,
					tostring(math.abs((tonumber(ask(a, "where", n1)) or 0) - final) < 2)
				)
			end
			ask(S, "home again", n1)
			act(S, "properties", "create")
			after(S, "properties", "change", "properties that the server changed", C1, "properties", nil)

			for _, p in { "characters", "remember interface", "make interfaces" } do
				ask(C1, p, nil)
			end
			act(S, "respawn", n1, 1)
			sees(C1, { "character events of a respawn", "characters", "interface after a respawn", "interface" })
			sees(C1, { "local interfaces after a respawn", "local interfaces" })
			sees(C1, { "first local interface after a respawn", "interface before spawn" })
			see("interfaces when CharacterAdded fired", C1, "interfaces at spawn", nil)
			see("server order of a respawn", S, "spawn order", n1)
			see("starter copies on the server after a respawn", S, "copies", n1)
			see("starter copies on their client after a respawn", C1, "copies", nil)
			after(S, "kill", n1, "death on its client", C1, "deaths", nil)
			see("death on the server", S, "deaths", nil)
			sleep(2.5)
			see("character events after RespawnTime", C1, "characters", nil)
			see("server order of a respawn after death", S, "spawn order", n1)
			see("starter copies on their client after a death", C1, "copies", nil)
			ask(S, "spawn order", n2)
			act(S, "kick", n2, 3)
			see("departures on the server", S, "departures", nil)
			see("server order of a leave", S, "spawn order", n2)
			see("departures on the other client", C1, "departures", nil)

			ask(C1, "traced", nil)
			act(S, "respawn with changes", n1, 1)
			see("order of a respawn with changes to its starter copies", C1, "traced", nil)
			ask(S, "add script", "client")
			for _, visit in { "first", "second" } do
				act(S, "respawn", n1, 1)
				beats(("in the %s character"):format(visit), C1)
			end
			ask(S, "take script", n1)
			for i, t in { "ServerStorage", n1, "nil", n1, "out and back", "Workspace" } do
				ask(S, "move script", t)
				beats(("moved to %s by the server, move %d"):format(if t == n1 then "the character" else t, i), C1)
			end
			act(S, "respawn", n1, 1)
			for _, t in { "nil", "the character", "out and back", "Workspace" } do
				ask(C1, "move script", t)
				beats(("moved to %s by its client"):format(t), C1)
			end
			ask(S, "add script", "server")
			beats("of the server", S)
			for i, t in { "ServerStorage", "Workspace", "nil", "Workspace", "out and back" } do
				ask(S, "move script", t)
				beats(("of the server moved to %s, move %d"):format(t, i), S)
			end
			ask(C1, "traced", nil)
			after(S, "order", Order.LATE, Order.LATE, C1, "traced", nil)
			context:attach("observations.tsv", "text/tab-separated-values", table.concat(rows, "\n"))
		end,
	}
end
