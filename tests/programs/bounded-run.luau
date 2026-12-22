--!strict

local process = require "@std/process"
local Bounded = require "../../src/lute/bounded"
local Runtime = require "../../src/lute/runtime"

local mechanism, marker = process.args[2], process.args[3]
local settings: Bounded.Settings = {
	mechanism = if mechanism == "tree" then "tree" else "auto",
	watchdog = { tostring(process.execPath()), "run", "src/lute/tree-watchdog.luau" },
}
local victim = { "/bin/sh", "-c", 'echo "$$ $PPID" > "$1.part"; mv "$1.part" "$1"; exec sleep 20', "victim", marker }
Bounded.runWith(victim, 30, Runtime.process.run, nil, settings)

return nil
