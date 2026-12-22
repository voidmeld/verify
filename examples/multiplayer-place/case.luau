--!strict

local Core = require "../../src/core"
local Order = require "./order"
local Probe = require "./probe"

local SETTLE = 0.5
local STEP = 0.25
local ARGUMENTS = {
	"table",
	"local instance",
	"instance key",
	"boolean key",
	"EnumItem key",
	"Vector3 key",
	"Vector2 key",
	"Color3 key",
	"CFrame key",
	"UDim key",
	"UDim2 key",
	"BrickColor key",
	"NumberRange key",
	"Rect key",
	"Font key",
	"Ray key",
	"Vector3int16 key",
	"Vector2int16 key",
	"player",
}
local UNMODELLED = {
	"mixed table",
	"table with a gap",
	"numeric dictionary",
	"function in an array",
	"fraction key",
	"table key",
	"function key",
	"thread key",
	"buffer key",
}

return function(sleep: (number) -> (), measuring: boolean): Core.NamedCase
	return {
		id = "multiplayer-place",
		name = "two clients observe one place",
		timeoutSeconds = 90,
		run = function(context: Core.Context)
			local rows: { string } = {}
			local function ask(actor: string, name: string, value: unknown): string
				local ok, answer = pcall(function(): string
					return context:perform(actor, Probe.operation, { name = name, value = value })
				end)
				return if ok then answer else "failed: " .. tostring(answer)
			end
			local function note(label: string, value: string)
				table.insert(rows, label .. "\t" .. value)
			end
			local function see(label: string, actor: string, name: string, value: unknown)
				note(label, ask(actor, name, value))
			end
			local names = { ask("client-1", "identity", nil), ask("client-2", "identity", nil) }
			note("clients have different players", tostring(names[1] ~= names[2]))
			see("another player on a client", "client-1", "isolation", nil)
			see("client containers on the server", "server", "containers", names[1])

			ask("client-1", "fire", "hello")
			sleep(SETTLE)
			note("server event sender", tostring(ask("server", "received", nil) == names[1] .. " sent hello"))
			see("events before a reply", "client-2", "received", nil)
			see("score changes of one frame", "client-1", "scores", nil)
			see("reply to the sender", "client-1", "received", nil)
			ask("server", "announce", "all")
			sleep(SETTLE)
			see("announcement on client 1", "client-1", "received", nil)
			see("announcement on client 2", "client-2", "received", nil)

			for _, kind in { "stored", "destroyed" } do
				ask("server", "announce gap", kind)
				sleep(SETTLE)
				see(kind .. " instance in an array", "client-1", "received", nil)
			end
			ask("client-2", "received", nil)

			for _, step in Order.STEPS do
				ask("server", "order", step)
				sleep(STEP)
				see("order of " .. step, "client-1", "traced", nil)
				if string.find(step, "ReplicatedFirst", 1, true) then
					see("ReplicatedFirst when " .. step, "client-1", "first tree", nil)
				end
			end
			see("held copy that left ReplicatedFirst", "client-1", "first copy", nil)

			for _, kind in ARGUMENTS do
				see("argument " .. kind, "client-1", "argument", kind)
			end
			if measuring then
				for _, kind in UNMODELLED do
					see("unmodelled " .. kind, "client-1", "argument", kind)
				end
			end
			see("invocation result", "client-1", "invoke", "ping")
			see("invocation error", "client-1", "invoke", "fail")
			ask("server", "answer later", nil)
			see("invocation before a callback", "client-1", "late", nil)
			see("client invocation result", "server", "invoke", { name = names[2], value = "ping" })
			see("client invocation error", "server", "invoke", { name = names[2], value = "fail" })
			ask("server", "queue", nil)
			sleep(SETTLE)
			see("log of three dropped events", "client-1", "dropped", "Loose")
			see("events before a listener", "client-1", "listen", nil)
			ask("server", "drop", "Shy 9")
			sleep(SETTLE)
			see("log of nine dropped events", "client-2", "dropped", "Shy")
			see("dropped events after a listener", "client-2", "glance", nil)
			ask("server", "drop", "Shy 9")
			sleep(SETTLE)
			see("log after a listener left", "client-2", "dropped", "Shy")
			ask("client-1", "flood", 3)
			sleep(SETTLE)
			see("log of dropped events on the server", "server", "dropped", "Loose")
			ask("server", "drop", "Flood 261")
			sleep(SETTLE)
			see("log of a full queue", "client-1", "dropped", "Flood")

			ask("client-1", "scribble", 99)
			sleep(SETTLE)
			see("local change on the server", "server", "score", nil)
			see("local change on the other client", "client-2", "score", nil)
			see("local change on its client", "client-1", "score", nil)
			see("local instance on the other client", "client-2", "scribbled", nil)
			ask("server", "set score", 5)
			sleep(SETTLE)
			see("server change over a local change", "client-1", "score", nil)

			ask("server", "crate", "create")
			sleep(SETTLE)
			see("parent before children", "client-2", "crates", nil)
			ask("server", "crate", "store")
			sleep(SETTLE)
			see("crate in ServerStorage", "client-2", "crate parent", nil)
			see("events of a stored crate", "client-2", "crates", nil)
			ask("server", "crate", "return")
			sleep(SETTLE)
			see("events of a returned crate", "client-2", "crates", nil)
			see("instances of a returned crate", "client-2", "distinct crates", nil)
			ask("server", "crate", "destroy")
			sleep(SETTLE)
			see("crate after Destroy", "client-2", "crate parent", nil)
			see("events of a destroyed crate", "client-2", "crates", nil)

			ask("server", "crate", "create")
			sleep(SETTLE)
			ask("client-2", "crates", nil)
			ask("server", "crate", "store")
			sleep(SETTLE)
			ask("server", "crate", "destroy")
			sleep(SETTLE)
			see("events of a crate destroyed in storage", "client-2", "crates", nil)
			ask("server", "nest", nil)
			ask("server", "first", nil)
			sleep(SETTLE)
			see("late changes in ReplicatedFirst", "client-2", "first", nil)
			see("instances nested in one frame", "client-2", "nested", nil)
			for _, hold in { "drop", "hold" } do
				ask("server", "parcel", "create")
				sleep(SETTLE)
				see("mark parcel " .. hold, "client-2", "mark parcel", hold)
				ask("server", "parcel", "store")
				sleep(SETTLE)
				see("parcel in ServerStorage " .. hold, "client-2", "parcel", nil)
				if hold == "hold" then
					see("held parcel in ServerStorage", "client-2", "held parcel", nil)
				end
				ask("server", "parcel", "return")
				sleep(SETTLE)
				see("returned parcel " .. hold, "client-2", "parcel", nil)
			end
			see("held parcel after its return", "client-2", "held parcel", nil)
			ask("server", "parcel", "store")
			sleep(SETTLE)
			ask("server", "parcel", "change")
			sleep(SETTLE)
			see("held parcel changed in storage", "client-2", "held parcel", nil)
			ask("server", "parcel", "return")
			sleep(SETTLE)
			see("parcel changed in storage", "client-2", "parcel", nil)

			see("server order of a first spawn", "server", "spawn order", names[1])
			see("local interface made before the first spawn", "client-1", "interface before spawn", nil)
			see("starter copies on the server", "server", "copies", names[1])
			see("starter copies on their client", "client-1", "copies", nil)
			ask("server", "tag copies", names[1])
			sleep(SETTLE)
			see("starter copies after a server change", "client-1", "copies", nil)
			ask("server", "interface", names[1])
			sleep(SETTLE)
			see("server interface on its owner", "client-1", "server interface", nil)
			see("server interface on the other client", "client-2", "server interface", nil)

			see("position before a move", "server", "shifted", names[1])
			ask("client-1", "shift", "own")
			sleep(SETTLE)
			see("own character moved by its client", "server", "shifted", names[1])
			ask("client-2", "shift", "other")
			sleep(SETTLE)
			see("character moved by another client", "server", "shifted", names[1])
			ask("client-1", "anchor", "on")
			ask("client-1", "shift", "own")
			sleep(SETTLE)
			see("character moved while its client anchors it", "server", "shifted", names[1])
			ask("client-1", "anchor", "off")
			sleep(SETTLE)
			see("character after its client released it", "server", "shifted", names[1])
			local before = tonumber(ask("server", "where", names[1])) or 0
			ask("client-1", "walk", "start")
			sleep(1)
			ask("server", "teleport", names[1])
			sleep(1)
			for _, actor in { "server", "client-1", "client-2" } do
				local at = tonumber(ask(actor, "where", names[1])) or 0
				note("walking player after a teleport on " .. actor, tostring(at - before > 1000))
			end
			ask("client-1", "walk", "stop")
			sleep(1)
			local final = tonumber(ask("server", "where", names[1])) or 0
			for _, actor in { "client-1", "client-2" } do
				local at = tonumber(ask(actor, "where", names[1])) or 0
				note("player who stopped, on " .. actor, tostring(math.abs(at - final) < 2))
			end
			ask("server", "home again", names[1])
			ask("server", "properties", "create")
			sleep(SETTLE)
			ask("server", "properties", "change")
			sleep(SETTLE)
			see("properties that the server changed", "client-1", "properties", nil)

			ask("client-1", "characters", nil)
			ask("client-1", "remember interface", nil)
			ask("client-1", "make interfaces", nil)
			ask("server", "respawn", names[1])
			sleep(1)
			see("character events of a respawn", "client-1", "characters", nil)
			see("interface after a respawn", "client-1", "interface", nil)
			see("local interfaces after a respawn", "client-1", "local interfaces", nil)
			see("first local interface after a respawn", "client-1", "interface before spawn", nil)
			see("interfaces when CharacterAdded fired", "client-1", "interfaces at spawn", nil)
			see("server order of a respawn", "server", "spawn order", names[1])
			see("starter copies on the server after a respawn", "server", "copies", names[1])
			see("starter copies on their client after a respawn", "client-1", "copies", nil)
			ask("server", "kill", names[1])
			sleep(SETTLE)
			see("death on its client", "client-1", "deaths", nil)
			see("death on the server", "server", "deaths", nil)
			sleep(2.5)
			see("character events after RespawnTime", "client-1", "characters", nil)
			see("server order of a respawn after death", "server", "spawn order", names[1])
			see("starter copies on their client after a death", "client-1", "copies", nil)
			ask("server", "spawn order", names[2])
			ask("server", "kick", names[2])
			sleep(3)
			see("departures on the server", "server", "departures", nil)
			see("server order of a leave", "server", "spawn order", names[2])
			see("departures on the other client", "client-1", "departures", nil)

			local function beats(label: string, actor: string)
				sleep(SETTLE)
				ask(actor, "script beats", nil)
				sleep(STEP)
				see("script " .. label, actor, "script beats", nil)
			end
			ask("client-1", "traced", nil)
			ask("server", "respawn with changes", names[1])
			sleep(1)
			see("order of a respawn with changes to its starter copies", "client-1", "traced", nil)
			ask("server", "add script", "client")
			for _, visit in { "first", "second" } do
				ask("server", "respawn", names[1])
				sleep(1)
				beats(("in the %s character"):format(visit), "client-1")
			end
			ask("server", "take script", names[1])
			for index, target in { "ServerStorage", names[1], "nil", names[1], "out and back", "Workspace" } do
				ask("server", "move script", target)
				local place = if target == names[1] then "the character" else target
				beats(("moved to %s by the server, move %d"):format(place, index), "client-1")
			end
			ask("server", "respawn", names[1])
			sleep(1)
			for _, target in { "nil", "the character", "out and back", "Workspace" } do
				ask("client-1", "move script", target)
				beats(("moved to %s by its client"):format(target), "client-1")
			end
			ask("server", "add script", "server")
			beats("of the server", "server")
			for index, target in { "ServerStorage", "Workspace", "nil", "Workspace", "out and back" } do
				ask("server", "move script", target)
				beats(("of the server moved to %s, move %d"):format(target, index), "server")
			end
			ask("client-1", "traced", nil)
			ask("server", "order", Order.LATE)
			sleep(SETTLE)
			see(Order.LATE, "client-1", "traced", nil)
			context:attach("observations.tsv", "text/tab-separated-values", table.concat(rows, "\n"))
		end,
	}
end
