--!strict

local Core = require "../../src/core"
local Probe = require "./probe"

local SETTLE = 0.5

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

			for _, kind in { "table", "local instance", "instance key", "player" } do
				see("argument " .. kind, "client-1", "argument", kind)
			end
			if measuring then
				for _, kind in { "mixed table", "table with a gap", "numeric dictionary", "function in an array" } do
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
			see("events before a listener", "client-1", "listen", nil)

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
			ask("client-2", "remember crate", nil)
			ask("server", "crate", "store")
			sleep(SETTLE)
			see("crate in ServerStorage", "client-2", "crate parent", nil)
			see("events of a stored crate", "client-2", "crates", nil)
			ask("server", "crate", "return")
			sleep(SETTLE)
			see("events of a returned crate", "client-2", "crates", nil)
			ask("client-2", "remember crate", nil)
			ask("server", "crate", "destroy")
			sleep(SETTLE)
			see("crate after Destroy", "client-2", "crate parent", nil)
			see("events of a destroyed crate", "client-2", "crates", nil)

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

			ask("client-1", "characters", nil)
			ask("client-1", "remember interface", nil)
			ask("server", "respawn", names[1])
			sleep(1)
			see("character events of a respawn", "client-1", "characters", nil)
			see("interface after a respawn", "client-1", "interface", nil)
			ask("server", "kill", names[1])
			sleep(SETTLE)
			see("death on its client", "client-1", "deaths", nil)
			see("death on the server", "server", "deaths", nil)
			sleep(2.5)
			see("character events after RespawnTime", "client-1", "characters", nil)
			ask("server", "kick", names[2])
			sleep(2)
			see("departures on the server", "server", "departures", nil)
			see("departures on the other client", "client-1", "departures", nil)
			context:attach("observations.tsv", "text/tab-separated-values", table.concat(rows, "\n"))
		end,
	}
end
